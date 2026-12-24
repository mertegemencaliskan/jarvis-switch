"use strict";

// Microphone and loudspeaker for the call and for Operator. The Mac does the hearing and speaking itself.

function to16k(input, rate) {
  const step = rate / 16000, out = new Int16Array(Math.floor(input.length / step));
  for (let i = 0; i < out.length; i++) {
    const from = Math.floor(i * step), to = Math.max(from + 1, Math.floor((i + 1) * step));
    let sum = 0;
    for (let k = from; k < to; k++) sum += input[k] ?? 0;
    out[i] = Math.max(-1, Math.min(1, sum / (to - from))) * 32767;
  }
  return out;
}

class Sound {
  /** Must start inside a tap, or a phone stays silent. */
  constructor() {
    this.audio = new AudioContext();
    this.audio.resume();
    this.out = this.audio.createAnalyser();
    this.out.fftSize = 256;
    this.out.connect(this.audio.destination);
    this.playing = new Set();
    this.until = 0;
    this.muted = false;
  }
  play(pcm, rate = 24000) {
    if (!pcm.length || this.audio.state === "closed") return;
    const buffer = this.audio.createBuffer(1, pcm.length, rate);
    buffer.copyToChannel(Float32Array.from(pcm, (x) => x / 32768), 0);
    const source = this.audio.createBufferSource();
    source.buffer = buffer;
    source.connect(this.out);
    this.until = Math.max(this.until, this.audio.currentTime + 0.02);
    source.start(this.until);
    this.until += buffer.duration;
    this.playing.add(source);
    source.onended = () => { this.playing.delete(source); if (!this.playing.size) this.onquiet?.(); };
  }
  quiet() {
    for (const source of this.playing) { source.onended = null; source.stop(); }
    this.playing.clear();
    this.until = 0;
  }
  get speaking() { return this.playing.size > 0; }
  async listen(heard) {
    const stream = await navigator.mediaDevices.getUserMedia({ audio: { echoCancellation: true, noiseSuppression: true, autoGainControl: true, channelCount: 1 } });
    if (this.audio.state === "closed") { stream.getTracks().forEach((t) => t.stop()); return; }
    this.stream = stream;
    const source = this.audio.createMediaStreamSource(stream), silent = this.audio.createGain();
    this.in = this.audio.createAnalyser();
    this.in.fftSize = 256;
    this.node = this.audio.createScriptProcessor(2048, 1, 1);
    silent.gain.value = 0;
    source.connect(this.in);
    source.connect(this.node);
    this.node.connect(silent).connect(this.audio.destination);
    this.node.onaudioprocess = (event) => { if (!this.muted) heard(event.inputBuffer.getChannelData(0), this.audio.sampleRate); };
  }
  deaf() {
    this.node?.disconnect();
    this.stream?.getTracks().forEach((t) => t.stop());
    this.node = this.stream = this.in = null;
  }
  close() { this.quiet(); this.deaf(); if (this.audio.state !== "closed") this.audio.close(); }
}

/** Cuts a running microphone into sentences: a word starts one, 0.6 s of silence ends it. */
function sentences(sound, ready, change) {
  let floor = 0.004, loud = 0, still = 0, parts = null, before = [], rest = 0;
  return (input, rate) => {
    let sum = 0;
    for (const x of input) sum += x * x;
    const level = Math.sqrt(sum / input.length), ms = 1000 * input.length / rate, pcm = to16k(input, rate);
    if (sound.speaking) { parts = null; loud = 0; before = []; rest = 300; return; }   // never answer his own voice
    if (rest > 0) { rest -= ms; return; }
    const voice = level > Math.max(0.012, floor * 3);
    if (!voice) floor = floor * 0.97 + level * 0.03;
    if (!parts) {
      before.push(pcm);
      if (before.length > 8) before.shift();
      loud = voice ? loud + ms : 0;
      if (loud > 110) { parts = before; before = []; still = 0; change(true); }
      return;
    }
    parts.push(pcm);
    still = voice ? 0 : still + ms;
    if (still > 600 || parts.length * ms > 25000) {
      const whole = parts;
      parts = null; loud = 0;
      change(false);
      ready(new Blob(whole));
    }
  };
}
const unpack = (text) => new Int16Array(Uint8Array.from(atob(text), (c) => c.charCodeAt(0)).buffer);
