// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

/// Words that say that something happens, in addresses, identifiers and names.
///
/// A list of words is never complete. It only adds questions: what is free is decided by the short
/// list in `AgentHarmlessControls.swift` and by the facts about the element.
enum AgentEffectWords {
  /// An effect on their own, as in `/orders/5/cancel`.
  static let verbs: Set<String> = [
    "accept", "add", "approve", "ban", "buy", "cancel", "charge", "checkout", "clear", "close",
    "deactivate", "decline", "delete", "deny", "destroy", "disable", "disconnect",
    "donate", "downvote", "erase", "follow", "kick", "leave", "like", "merge", "pay",
    "publish", "purchase", "purge", "reboot", "redeem", "reject", "remove", "restart", "revoke",
    "rsvp",
    "send", "shutdown", "submit", "subscribe", "suspend", "terminate", "transfer", "trash",
    "unblock", "unfollow", "uninstall", "unlink", "unpublish", "unsubscribe", "upvote", "vote",
    "wipe",
    "withdraw",
    // Two words that are an effect only together.
    "addtobag", "addtobasket", "booknow",
    "claimnow", "completeorder", "completepayment", "completepurchase", "confirmorder",
    "downgradeplan", "emptycart", "emptytrash", "factoryreset", "makepayment", "optin", "optout",
    "ordernow", "placebet", "placebid", "placeorder", "poweroff", "switchplan", "turnoff",
    "upgradenow", "upgradeplan",
  ]

  /// What a person does with a click. In an address most of these are names of pages.
  private static let verbsOfButtons: Set<String> = [
    "activate", "agree", "allow", "apply", "archive", "authorize", "bet", "bid", "block", "book",
    "call", "claim", "confirm", "continue", "enable", "enroll", "forward", "grant", "install",
    "invite", "join", "logout", "move", "order", "ok", "proceed", "refund", "reply", "report",
    "reset", "save", "share", "sign", "signout", "sell", "start", "stop", "upload", "verify", "yes",
  ]

  private static let hebrewVerbs: Set<String> = [
    "אשר", "אשרו", "אישור", "בטל", "ביטול", "דחה", "הזמן", "הסר", "הסרה", "הסרת", "העבר", "העברה",
    "הפעל", "הצטרף", "הרשם", "הירשם", "השבת", "חסום", "כן", "מחק", "מחיקה", "מחיקת", "מסכים",
    "מאשר", "משוך", "משיכה", "משיכת", "נתק", "פרסם", "קבל", "קנה", "רכוש", "שלח", "שלם", "שמור",
    "שתף", "תשלום",
  ]

  /// What cannot be taken back, or gives something away.
  private static let heavyVerbs: Set<String> = [
    "allow", "approve", "authorize", "bet", "bid", "buy", "charge", "deactivate", "delete",
    "destroy", "donate", "erase", "grant", "order", "pay", "publish", "purchase", "purge", "refund",
    "sell", "terminate", "transfer", "uninstall", "unsubscribe", "wipe", "withdraw",
    "אשר", "אשרו", "הזמן", "העבר", "מאשר", "מחק", "משוך", "פרסם", "קנה", "רכוש", "שלם",
  ]

  private static let objects: Set<String> = [
    "access", "account", "accounts", "ad", "address", "album", "all", "app", "appointment",
    "backup", "balance", "bank", "bid", "booking", "branch", "campaign", "card", "cart", "comment",
    "comments", "contact", "contacts", "credit", "database", "device", "devices", "document",
    "domain", "draft", "drafts", "email", "emails", "entry", "event", "file", "files", "folder",
    "friend", "funds", "group", "history", "image", "invitation", "invite", "invoice", "item",
    "items", "key", "keys", "list", "listing", "member", "membership", "message", "messages",
    "money", "note", "offer", "order", "orders", "page", "payment", "permission", "photo", "plan",
    "post", "posts", "product", "profile", "project", "record", "repository", "request",
    "reservation", "role", "router", "row", "rule", "server", "session", "sessions", "site",
    "subscription", "system", "task", "team", "terms", "ticket", "token", "tokens", "transaction",
    "user", "users", "video", "webhook",
  ]

  private static let fillers: Set<String> = [
    "a", "action", "again", "btn", "button", "by", "confirm", "confirmed", "do", "for", "forever",
    "form", "from", "in", "it", "link", "me", "my", "new", "now", "old", "out", "permanently",
    "please", "really", "selected", "that", "the", "this", "to", "your",
  ]

  private static let wordsAroundAVerb = objects.union(fillers)

  /// `true` for a part of an address or an identifier that is a verb with nothing but objects
  /// around it, as in `delete`, `deleteUserAccount` and `confirm-delete`, but not for a title that
  /// contains such a word.
  static func isEffect(_ part: String) -> Bool {
    let name = letters(of: part)
    return hebrewVerbs.contains(name)
      || verbs.contains { verb in
        name.ranges(of: verb).contains { range in
          isMade(String(name[..<range.lowerBound]), of: wordsAroundAVerb)
            && isMade(String(name[range.upperBound...]), of: wordsAroundAVerb)
        }
      }
  }

  /// `true` if one of the words is a verb a button can stand for.
  static func containsVerb(_ words: some Sequence<String>) -> Bool {
    words.contains {
      verbs.contains($0) || verbsOfButtons.contains($0) || hebrewVerbs.contains($0)
    }
  }

  static func containsHeavyVerb(_ words: some Sequence<String>) -> Bool {
    words.contains(where: heavyVerbs.contains)
  }

  static func words(in text: String) -> [String] {
    text.split { !($0.isLetter || $0.isNumber) }.map(String.init)
  }

  /// `true` if `text` is one or more of these words without anything in between, as in
  /// `verifyemail`. An empty text is made of nothing and passes.
  static func isMade(_ text: String, of vocabulary: Set<String>) -> Bool {
    let characters = Array(text)
    let longest = 24
    guard characters.count <= 80 else { return false }
    var reachable = [true] + [Bool](repeating: false, count: characters.count)
    for end in characters.indices.map({ $0 + 1 }) {
      reachable[end] = (max(0, end - longest)..<end).contains { start in
        reachable[start] && vocabulary.contains(String(characters[start..<end]))
      }
    }
    return reachable[characters.count]
  }

  private static func letters(of text: String) -> String {
    text.lowercased().filter(\.isLetter)
  }
}
