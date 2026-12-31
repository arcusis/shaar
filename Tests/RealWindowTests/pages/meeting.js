// Synthetic tracks have no device input and no audio output.
async function call() {
    const start = performance.now();
    const canvas = document.createElement('canvas');
    canvas.width = 640;
    canvas.height = 360;
    const drawing = canvas.getContext('2d');
    const timer = setInterval(() => {
        drawing.fillStyle = 'green';
        drawing.fillRect(0, 0, 640, 360);
        drawing.fillStyle = 'white';
        drawing.fillRect(performance.now() % 600, 20, 40, 40);
    }, 33);
    const stream = canvas.captureStream(30);
    const audio = new AudioContext({sinkId: {type: 'none'}});
    const microphone = audio.createMediaStreamDestination();
    const tone = audio.createOscillator();
    tone.connect(microphone);
    tone.start();
    stream.addTrack(microphone.stream.getAudioTracks()[0]);
    const sender = new RTCPeerConnection(callConfiguration());
    sender.onicegatheringstatechange = () => { window.diagnostics[sender.iceGatheringState] = performance.now() - start; };
    sender.oniceconnectionstatechange = () => window.diagnostics.states.push(sender.iceConnectionState);
    sender.addEventListener("icecandidate", event => window.diagnostics.ice.push(event.candidate?.type ?? "end"));
    const receiver = document.querySelector('iframe').contentWindow;
    try {
        for (const track of stream.getTracks()) sender.addTrack(track, stream);
        const setup = performance.now() - start;
        const firstFrame = await receiver.receive(sender, start);
        if (sender.iceGatheringState !== "complete") {
            await Promise.race([new Promise(resolve => {
                sender.addEventListener("icegatheringstatechange", () => {
                    if (sender.iceGatheringState === "complete") resolve();
                });
            }), new Promise(resolve => setTimeout(resolve, 2000))]);
        }
        const stats = [...(await sender.getStats()).values()];
        const sent = stats.find(row => row.type === 'outbound-rtp' && row.kind === 'video');
        return {...window.diagnostics, pair: selectedPair(stats), setup, firstFrame, codec: stats.find(row => row.id === sent.codecId)?.mimeType,
                encoder: sent.encoderImplementation, efficient: sent.powerEfficientEncoder};
    } finally {
        clearInterval(timer);
        stream.getTracks().forEach(track => track.stop());
        sender.close();
        receiver.peer?.close();
        await audio.close();
    }
}

document.querySelector('button').onclick = () => {
    window.diagnostics = {ice: [], states: []};
    window.result = Promise.race([call(), new Promise(resolve =>
        setTimeout(() => resolve({error: "frame timeout", ...window.diagnostics}), 15000))])
        .catch(error => ({error: error.name, message: error.message}));
};

async function attempt(action) {
    try { return await action(); } catch (error) { return error.name; }
}

async function codecs() {
    const results = {};
    for (const codec of ['avc1.42001E', 'vp09.00.10.08', 'av01.0.04M.08']) {
        const video = {width: 640, height: 360,
                       bitrate: 500000, framerate: 30};
        results[codec] = {};
        for (const direction of ['encodingInfo', 'decodingInfo']) {
            const config = {...video};
            config.contentType = 'video/' + ({avc1:'H264', vp09:'VP9', av01:'AV1'})[codec.split('.')[0]];
            results[codec][direction] = await attempt(async () => {
                const {supported, smooth, powerEfficient} =
                    await navigator.mediaCapabilities[direction]({type: 'webrtc', video: config});
                return {supported, smooth, powerEfficient};
            });
        }
        const config = {codec, width: 640, height: 360, hardwareAcceleration: 'prefer-hardware'};
        results[codec].encoder = await attempt(async () => (await VideoEncoder.isConfigSupported(config)).supported);
        results[codec].decoder = await attempt(async () => (await VideoDecoder.isConfigSupported(config)).supported);
    }
    return results;
}

async function capabilities() {
    const n = navigator;
    const devices = n.mediaDevices;
    const video = document.createElement('video');
    const hints = ['architecture','bitness','fullVersionList','model','platformVersion','uaFullVersion','wow64','formFactors'];
    const data = await attempt(() => n.userAgentData.getHighEntropyValues(hints));
    const permissions = {};
    for (const name of ['camera','microphone','notifications','local-network','loopback-network','storage-access']) {
        const start = performance.now();
        const state = await attempt(async () => (await n.permissions.query({name})).state);
        permissions[name] = {state, ms: performance.now() - start};
    }
    return {
        embedded: await embedded(), ua: n.userAgent, data, permissions, codecs: await codecs(),
        devices: await attempt(async () => (await devices.enumerateDevices()).map(device => device.kind)),
        camera: !!devices?.getUserMedia, screen: !!devices?.getDisplayMedia, sink: !!video.setSinkId,
        insertable: !!RTCRtpSender.prototype.createEncodedStreams, transform: !!window.RTCRtpScriptTransform,
        isolated: crossOriginIsolated, sharedBuffer: !!window.SharedArrayBuffer, wasm: !!window.WebAssembly,
        webgpu: await attempt(async () => !!await n.gpu.requestAdapter()),
        webgl: !!document.createElement('canvas').getContext('webgl2'),
        hid: !!n.hid, session: !!n.mediaSession, wake: !!n.wakeLock, fedcm: !!window.IdentityCredential,
        notifications: window.Notification?.permission, push: !!window.PushManager,
        sharedWorker: !!window.SharedWorker, indexedDB: !!window.indexedDB,
        serviceWorker: !!n.serviceWorker, storage: !!document.requestStorageAccess,
        frame: !!frames[0].receive, visibility: document.visibilityState
    };
}

async function embedded() {
    const frame = document.createElement('iframe');
    const source = new URL('/embedded-meeting.html', location.href);
    source.hostname = 'localhost';
    frame.hidden = true;
    frame.src = source;
    return new Promise(resolve => {
        function receiveStorage(event) {
            if (event.source !== frame.contentWindow || event.origin !== source.origin) return;
            removeEventListener('message', receiveStorage);
            resolve(event.data);
        }
        addEventListener('message', receiveStorage);
        document.body.append(frame);
        setTimeout(() => resolve({error: "storage timeout"}), 3000);
    });
}

function callConfiguration() {
    const query = new URLSearchParams(location.search);
    const address = '127.0.0.1:' + query.get('port');
    const relay = query.get('relay');
    if (!relay) return {iceServers: [{urls: 'stun:' + address}]};
    const server = {urls: 'turn:' + address + '?transport=' + relay, username: 'caller', credential: 'loopback'};
    return {iceTransportPolicy: 'relay', iceServers: [server]};
}

function selectedPair(stats) {
    const transport = stats.find(item => item.type === 'transport' && item.selectedCandidatePairId);
    const pair = stats.find(item => item.id === transport?.selectedCandidatePairId);
    const local = stats.find(item => item.id === pair?.localCandidateId);
    const remote = stats.find(item => item.id === pair?.remoteCandidateId);
    return {local: local?.candidateType, remote: remote?.candidateType,
            protocol: local?.relayProtocol || local?.protocol};
}

async function effects() {
    async function elapsed(action) {
        const start = performance.now();
        const value = await attempt(action);
        return {value, ms: performance.now() - start};
    }
    const webgl = await elapsed(() => !!document.createElement('canvas').getContext('webgl2'));
    const webgpu = await elapsed(async () => {
        const adapter = await navigator.gpu.requestAdapter();
        if (!adapter) return false;
        const device = await adapter.requestDevice();
        device.destroy();
        return true;
    });
    const threads = await elapsed(() => {
        const memory = new WebAssembly.Memory({initial: 1, maximum: 2, shared: true});
        return memory.buffer instanceof SharedArrayBuffer;
    });
    return {webgl, webgpu, threads, isolated: crossOriginIsolated};
}

function popupProbe() {
    document.querySelector('button').onclick = () => {
        window.popupResult = new Promise(resolve => {
            const url = new URL('/embedded-meeting.html?popup=1', location.href);
            url.hostname = 'localhost';
            const child = window.open(url, '_blank', 'popup,width=460,height=400');
            if (!child) return resolve({error: 'blocked'});
            addEventListener('message', function reply(event) {
                if (event.origin !== url.origin || event.source !== child) return;
                removeEventListener('message', reply);
                resolve({reply: event.data});
            });
            setTimeout(() => resolve({error: 'no reply'}), 5000);
        });
    };
    return true;
}

async function runChecks() {
    await report('effects', await effects());
    await report('capabilities', await capabilities());
    await report('renew', await embedded());
    popupProbe();
    document.querySelector('button').addEventListener('click', () => {
        window.popupResult.then(value => report('popup', value));
    });
}

function askForDevices(kind) {
    const constraints = {video: kind !== 'microphone', audio: kind !== 'camera'};
    document.querySelector('button').onclick = async () => {
        const start = performance.now();
        try {
            const stream = await navigator.mediaDevices.getUserMedia(constraints);
            stream.getTracks().forEach(track => track.stop());
            report('answer', {error: 'unexpected grant'});
        } catch (error) {
            report('answer', {answer: error.name, ms: performance.now() - start});
        }
    };
}

const mode = new URLSearchParams(location.search).get('mode');
if (mode === 'checks') {
    addEventListener('load', () => runChecks().catch(error => report('failed', {error: error.message})));
} else if (mode === 'call') {
    document.querySelector('button').addEventListener('click', () => {
        window.result.then(value => report('result', value));
    });
} else if (mode) {
    askForDevices(mode);
}
