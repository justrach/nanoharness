// Run the keyboard's embedded capture page with synthetic Web Audio inputs.
import assert from 'node:assert/strict';
import {readFileSync} from 'node:fs';
import {test} from 'node:test';
import vm from 'node:vm';

const source = readFileSync(new URL('../apps/ios/HarnessKeyboard/KeyboardWebCapture.swift', import.meta.url), 'utf8');
const page = source.split('<script>')[1].split('</script>')[0];

function fixture() {
  const events = [];
  const tracks = [];
  const timers = new Map();
  let processor, timerID = 0;
  const window = {
    webkit: {messageHandlers: {cgAudio: {postMessage: event => events.push(event)}}},
    AudioContext: class {
      state = 'running';
      sampleRate = 16000;
      createMediaStreamSource() { return {connect() {}, disconnect() {}}; }
      createScriptProcessor() { return processor = {connect() {}, disconnect() {}}; }
      close() { return Promise.resolve(); }
    },
  };
  const navigator = {mediaDevices: {getUserMedia: async () => {
    const track = { muted: true, readyState: 'live', stop() { this.readyState = 'ended'; } };
    tracks.push(track);
    return {getAudioTracks: () => [track], getTracks: () => [track]};
  }}};
  vm.runInNewContext(page, {
    window, navigator, btoa, setInterval: () => 1, clearInterval() {},
    setTimeout(fn) { timers.set(++timerID, fn); return timerID; },
    clearTimeout(id) { timers.delete(id); },
  });
  return {window, tracks, events, async expire() {
    for (const [id, fn] of [...timers]) { timers.delete(id); await fn(); }
  }, get buffer() {
    const node = processor;
    return () => node.onaudioprocess({inputBuffer: {getChannelData: () => new Float32Array([0.2, -0.2])}});
  }};
}

test('opening the graph does not forward muted or ended microphone buffers', async () => {
  const f = fixture();
  const {window, events} = f;
  const audio = () => events.filter(e => e.type === 'pcm');
  await window.cgStart(true, 1);
  const {buffer, tracks: [track]} = f;
  buffer();
  assert.equal(audio().length, 0);
  track.muted = false;
  buffer();
  assert.equal(audio().length, 1);
  track.readyState = 'ended';
  buffer();
  assert.equal(audio().length, 1);
  await window.cgStop(true);
});

test('a stalled input reopens once, rejecting callbacks from the abandoned graph', async () => {
  const f = fixture();
  await f.window.cgStart(true, 7);
  const late = f.buffer;
  await f.expire();
  assert.equal(f.tracks.length, 2);
  assert.equal(f.tracks[0].readyState, 'ended');
  await f.expire();
  assert.equal(f.tracks.length, 2);
  f.tracks[1].muted = false;
  late();
  f.buffer();
  assert.deepEqual(f.events.map(e => e.type), ['capability', 'started', 'pcm']);
  assert.equal(f.events.at(-1).take, 7);
  await f.window.cgStop(true);
});

test('neither a cancelled nor a recording take reopens the microphone', async () => {
  const f = fixture();
  await f.window.cgStart(true, 1);
  await f.window.cgStop(true);
  await f.expire();
  assert.equal(f.tracks.length, 1);
  await f.window.cgStart(true, 2);
  f.tracks[1].muted = false;
  f.buffer();
  await f.expire();
  assert.equal(f.tracks.length, 2);
  await f.window.cgStop(true);
});
