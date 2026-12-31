// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#import "include/ChromiumBridge.h"
#import <objc/runtime.h>

// ShaarPageHostWindow in shaar_page_view_host.mm calls postOrdered immediately
// after super's orderWindow:relativeTo:. Its visibility observer can wait for
// renderer IPC before AppKit commits the order. Only coalesce that notification
// during a closing host's orderOut. All AppKit notifications still run normally.
namespace {
using PostOrdered = void (*)(NSWindow *, SEL);
static char closingHostKey;

PostOrdered InstallOrderDeferral(Class host, SEL selector) {
  static PostOrdered original = nullptr;
  static dispatch_once_t once;
  dispatch_once(&once, ^{
    Method method = class_getInstanceMethod(host, selector);
    if (!method || method == class_getInstanceMethod(class_getSuperclass(host), selector) ||
        method_getNumberOfArguments(method) != 2)
      return;
    const char *types = method_getTypeEncoding(method);
    if (!types || types[0] != 'v') return;
    original = reinterpret_cast<PostOrdered>(method_getImplementation(method));
    IMP replacement = imp_implementationWithBlock(^(NSWindow *window) {
      if (objc_getAssociatedObject(window, &closingHostKey)) {
        objc_setAssociatedObject(window, &closingHostKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        return;
      }
      original(window, selector);
    });
    method_setImplementation(method, replacement);
  });
  return original;
}
}  // namespace

void (^ARCOrderOutClosingWindow(NSWindow *window))(void) {
  Class host = NSClassFromString(@"ShaarPageHostWindow");
  SEL selector = NSSelectorFromString(@"postOrdered");
  PostOrdered post = host && [window isKindOfClass:host]
                         ? InstallOrderDeferral(host, selector)
                         : nullptr;
  if (!post || objc_getAssociatedObject(window, &closingHostKey)) {
    [window orderOut:nil];
    return nil;
  }
  objc_setAssociatedObject(window, &closingHostKey, @NO, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
  BOOL pending = NO;
  @try {
    [window orderOut:nil];
    pending = [objc_getAssociatedObject(window, &closingHostKey) boolValue];
  } @finally {
    objc_setAssociatedObject(window, &closingHostKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
  }
  if (!pending) return nil;
  __weak NSWindow *weakWindow = window;
  return ^{
    NSWindow *current = weakWindow;
    if (current && !current.isVisible) post(current, selector);
  };
}


#include <atomic>
#include <dlfcn.h>
#include <mach/mach.h>
#include <mach/thread_act.h>
#include <map>
#include <pthread.h>
#include <set>
#include <sstream>
#include <string>
#include <unistd.h>
#include <vector>

namespace {
struct ProfileSample {
  int32_t phase;
  uint32_t depth;
  uintptr_t pcs[32];
};

static std::atomic<bool> gProfileRunning{false};
static std::atomic<int32_t> gProfilePhase{1};
static pthread_t gProfileThread;
static mach_port_t gMainMachThread = MACH_PORT_NULL;
static std::vector<ProfileSample> *gSamples = nullptr;

static uintptr_t StripPAC(uintptr_t addr) {
#if defined(__arm64__)
  return addr & 0x00007fffffffffffULL;
#else
  return addr;
#endif
}

static void *ProfileWorker(void *) {
  while (gProfileRunning.load(std::memory_order_relaxed)) {
    usleep(1000);
    if (!gProfileRunning.load(std::memory_order_relaxed)) break;
    if (gSamples->size() >= 4096) break;
    ProfileSample sample{};
    sample.phase = gProfilePhase.load(std::memory_order_relaxed);
    if (thread_suspend(gMainMachThread) == KERN_SUCCESS) {
#if defined(__arm64__)
      arm_thread_state64_t state{};
      mach_msg_type_number_t count = ARM_THREAD_STATE64_COUNT;
      if (thread_get_state(gMainMachThread, ARM_THREAD_STATE64,
                           reinterpret_cast<thread_state_t>(&state), &count) == KERN_SUCCESS) {
        uintptr_t pc = StripPAC(static_cast<uintptr_t>(arm_thread_state64_get_pc(state)));
        uintptr_t fp = StripPAC(static_cast<uintptr_t>(arm_thread_state64_get_fp(state)));
        uintptr_t sp = StripPAC(static_cast<uintptr_t>(arm_thread_state64_get_sp(state)));
        uintptr_t lr = StripPAC(static_cast<uintptr_t>(arm_thread_state64_get_lr(state)));
        uint32_t d = 0;
        if (pc) sample.pcs[d++] = pc;
        if (lr && lr != pc && d < 32) sample.pcs[d++] = lr;
        uintptr_t prev_fp = 0;
        while (d < 32 && fp >= sp && fp < sp + (8ULL * 1024 * 1024) && (fp & 7) == 0 && fp > prev_fp) {
          uintptr_t *frame = reinterpret_cast<uintptr_t *>(fp);
          uintptr_t next_fp = StripPAC(frame[0]);
          uintptr_t ret_pc = StripPAC(frame[1]);
          if (!ret_pc) break;
          if (d == 0 || sample.pcs[d - 1] != ret_pc) sample.pcs[d++] = ret_pc;
          prev_fp = fp;
          fp = next_fp;
        }
        sample.depth = d;
      }
#endif
      thread_resume(gMainMachThread);
    }
    if (sample.depth > 0) gSamples->push_back(sample);
  }
  return nullptr;
}

static std::string SymbolForPC(uintptr_t pc) {
  Dl_info info{};
  if (dladdr(reinterpret_cast<const void *>(pc), &info)) {
    const char *lib = info.dli_fname ? strrchr(info.dli_fname, '/') : nullptr;
    const char *libName = lib ? lib + 1 : (info.dli_fname ? info.dli_fname : "?");
    if (info.dli_sname) {
      uintptr_t off = pc - reinterpret_cast<uintptr_t>(info.dli_saddr);
      return std::string(libName) + "!" + info.dli_sname + "+" + std::to_string(off);
    }
    uintptr_t off = pc - reinterpret_cast<uintptr_t>(info.dli_fbase);
    char buf[64];
    snprintf(buf, sizeof(buf), "%s+0x%lx", libName, static_cast<unsigned long>(off));
    return std::string(buf);
  }
  char buf[32];
  snprintf(buf, sizeof(buf), "0x%lx", static_cast<unsigned long>(pc));
  return std::string(buf);
}

static void DumpPhase(FILE *f, const char *title, int32_t wantPhase,
                      const std::vector<ProfileSample> &samples,
                      const std::map<uintptr_t, std::string> &symCache) {
  std::map<std::string, int> leafCounts;
  std::map<std::string, int> inclCounts;
  std::map<std::string, int> stackCounts;
  int total = 0;
  for (const auto &s : samples) {
    if (wantPhase != 0 && s.phase != wantPhase) continue;
    total++;
    if (s.depth > 0) leafCounts[symCache.at(s.pcs[0])]++;
    std::set<std::string> seen;
    std::ostringstream st;
    for (uint32_t i = 0; i < s.depth; i++) {
      const auto &name = symCache.at(s.pcs[i]);
      seen.insert(name);
      if (i < 10) {
        if (i) st << " <- ";
        st << name;
      }
    }
    for (const auto &name : seen) inclCounts[name]++;
    stackCounts[st.str()]++;
  }
  fprintf(f, "\n=== %s (samples=%d) ===\n", title, total);
  auto printTop = [&](const char *kind, const std::map<std::string, int> &m, int limit) {
    std::vector<std::pair<int, std::string>> vec;
    for (const auto &kv : m) vec.push_back({kv.second, kv.first});
    std::sort(vec.begin(), vec.end(), [](const auto &a, const auto &b) { return a.first > b.first; });
    fprintf(f, "-- %s --\n", kind);
    for (int i = 0; i < static_cast<int>(vec.size()) && i < limit; i++) {
      fprintf(f, "  %4d  %s\n", vec[i].first, vec[i].second.c_str());
    }
  };
  printTop("TOP LEAF", leafCounts, 15);
  printTop("TOP INCLUSIVE", inclCounts, 20);
  printTop("TOP STACKS (top 10 frames)", stackCounts, 12);
}
}  // namespace

void ARCWindowCloseProfileStart(void) {
  if (gProfileRunning.exchange(true)) return;
  gProfilePhase.store(1, std::memory_order_relaxed);
  gMainMachThread = mach_thread_self();
  if (!gSamples) gSamples = new std::vector<ProfileSample>();
  gSamples->clear();
  gSamples->reserve(1024);
  pthread_create(&gProfileThread, nullptr, ProfileWorker, nullptr);
}

void ARCWindowCloseProfileSetPhase(int32_t phase) {
  gProfilePhase.store(phase, std::memory_order_relaxed);
}

void ARCWindowCloseProfileStopAndDump(void) {
  if (!gProfileRunning.exchange(false)) return;
  pthread_join(gProfileThread, nullptr);
  if (gMainMachThread != MACH_PORT_NULL) {
    mach_port_deallocate(mach_task_self(), gMainMachThread);
    gMainMachThread = MACH_PORT_NULL;
  }
  if (!gSamples) return;
  std::map<uintptr_t, std::string> symCache;
  for (const auto &s : *gSamples) {
    for (uint32_t i = 0; i < s.depth; i++) {
      if (symCache.find(s.pcs[i]) == symCache.end()) {
        symCache[s.pcs[i]] = SymbolForPC(s.pcs[i]);
      }
    }
  }
  FILE *f = fopen("/tmp/a4-inproc-profile.txt", "w");
  if (f) {
    DumpPhase(f, "COMBINED (orderOut + flush)", 0, *gSamples, symCache);
    DumpPhase(f, "PHASE 1: orderOut", 1, *gSamples, symCache);
    DumpPhase(f, "PHASE 2: CATransaction.flush", 2, *gSamples, symCache);
    fclose(f);
  }
}
