// 작업이 끝날 때 화면 가장자리 빛. 앱(DuoPulse.swift)의 수식을 그대로 옮겼다.
// 빛은 노치 아래에서 원으로 쏟아져 가장자리를 타고 흘러내리고, 앞머리가 밝게 지나간다.
// 1.7초쯤 다 차오르고, 2.25초부터 3초에 걸쳐 사라진다.

const VERTEX = `
attribute vec2 aPos;
varying vec2 vUv;
void main() {
  vUv = aPos * 0.5 + 0.5;
  gl_Position = vec4(aPos, 0.0, 1.0);
}`;

const FRAGMENT = `
precision highp float;
varying vec2 vUv;
uniform vec2 uSize;
uniform vec2 uOrigin;
uniform float uRadius;
uniform float uProgress;
uniform float uFront;
uniform float uEnvelope;
uniform float uAlpha;
uniform float uRim;
uniform float uPrism;
uniform vec3 uTint;

float smoother(float e0, float e1, float x) {
  float t = clamp((x - e0) / (e1 - e0), 0.0, 1.0);
  return t * t * t * (t * (t * 6.0 - 15.0) + 10.0);
}
float smoothS(float e0, float e1, float x) {
  float t = clamp((x - e0) / (e1 - e0), 0.0, 1.0);
  return t * t * (3.0 - 2.0 * t);
}
float roundedRect(vec2 p, vec2 extent, float r) {
  vec2 q = abs(p) - (extent - vec2(r));
  return length(max(q, 0.0)) + min(max(q.x, q.y), 0.0) - r;
}
// 노치에서 퍼지는 원의 테. 앞은 짧게 밝고, 지나간 뒤는 길게 식는다.
float ring(float dist, float radius, float band, float tail) {
  float outer = clamp((radius - dist) / band, 0.0, 1.0);
  float inner = clamp((radius - band - dist) / (band * tail), 0.0, 1.0);
  return max(0.0, outer - inner);
}
vec3 spectrum(float t) {
  t = clamp(t, 0.0, 1.0);
  vec3 c0 = vec3(0.30, 0.42, 1.0);
  vec3 c1 = vec3(0.20, 0.80, 0.95);
  vec3 c2 = vec3(0.35, 0.90, 0.45);
  vec3 c3 = vec3(1.0, 0.82, 0.25);
  vec3 c4 = vec3(1.0, 0.35, 0.30);
  if (t < 0.35) return mix(c0, c1, smoothS(0.0, 1.0, t / 0.35));
  if (t < 0.55) return mix(c1, c2, smoothS(0.0, 1.0, (t - 0.35) / 0.2));
  if (t < 0.72) return mix(c2, c3, smoothS(0.0, 1.0, (t - 0.55) / 0.17));
  return mix(c3, c4, smoothS(0.0, 1.0, (t - 0.72) / 0.28));
}

void main() {
  // 화면 왼쪽 위가 원점인 점 단위
  vec2 px = vec2(vUv.x, 1.0 - vUv.y) * uSize;
  float inside = max(0.0, -roundedRect(px - uSize * 0.5, uSize * 0.5, uRadius));
  float band = min(uSize.x, uSize.y) * 0.14;
  // 가장자리에서 안쪽으로 옅어진다. 안쪽 끝은 조금 더 흐린다.
  float border = 1.0 - smoother(0.0, band * 1.12, inside);
  if (uRim > 1.001) border = pow(border, uRim);

  float reach = length(vec2(max(uOrigin.x, uSize.x - uOrigin.x), uSize.y - uOrigin.y)) * 1.05;
  float soft = reach * 0.45;
  float radius = uProgress * (reach + soft);
  float dist = length(px - uOrigin);
  float reveal = uProgress >= 1.0 ? 1.0 : smoothS(0.0, 1.0, clamp((radius - dist) / soft, 0.0, 1.0));
  float front = ring(dist, radius, soft * 0.5, 3.5);

  float poured = border * reveal;
  float frontMask = border * front;
  float tintShare = 1.0 - 0.25 * uPrism;
  float tintMask = 0.34 * frontMask * uFront * tintShare + 0.44 * poured * uEnvelope * tintShare;
  float a = clamp(tintMask * poured * uEnvelope, 0.0, 1.0);

  // 프리즘을 쓰는 도구는 남는 테두리 색에도 무지개를 살짝 섞는다
  vec2 uv = vec2(px.x / uSize.x, 1.0 - px.y / uSize.y);
  vec3 wash = mix(uTint, spectrum(uv.y * 0.75 + uv.x * 0.35 - 0.05), 0.28 * uPrism);

  // 앞머리 빛. 어두운 앱 색도 빛으로 보이게 흰색 쪽으로 들어 올린다.
  vec3 lifted = uTint + (1.0 - uTint) * 0.45;
  vec3 light = lifted * frontMask * 0.4 * uFront * (1.0 - 0.3 * uPrism);
  if (uPrism > 0.001) {
    float gap = reach * 0.45 * 0.5 * 0.22;
    float opened = min(1.0, uProgress * 4.0);
    float rainbow = 0.17 * uFront * uPrism;
    light += vec3(1.0, 0.25, 0.30) * 0.45 * rainbow * border * ring(dist, radius + 4.0 * gap * opened * uProgress, gap * 1.6, 2.0);
    light += vec3(1.0, 0.78, 0.20) * 0.75 * rainbow * border * ring(dist, radius + 3.0 * gap * opened * uProgress, gap * 1.6, 2.0);
    light += vec3(0.35, 0.95, 0.45) * 0.85 * rainbow * border * ring(dist, radius + 2.0 * gap * opened * uProgress, gap * 1.6, 2.0);
    light += vec3(0.20, 0.85, 1.0) * 0.9 * rainbow * border * ring(dist, radius + 1.0 * gap * opened * uProgress, gap * 1.6, 2.0);
  }
  // 미리 곱한 알파: 뒤 화면 위에 앱 색을 a만큼 섞고, 빛은 더한다
  gl_FragColor = vec4((wash * a + light) * uAlpha, a * uAlpha);
}`;

const FALL_START = 2.25;
const FALL_LENGTH = 3;
const POUR = 1.35;

const smootherstep = (e0, e1, x) => {
  const t = Math.min(1, Math.max(0, (x - e0) / (e1 - e0)));
  return t * t * t * (t * (t * 6 - 15) + 10);
};
const smoothstep = (e0, e1, x) => {
  const t = Math.min(1, Math.max(0, (x - e0) / (e1 - e0)));
  return t * t * (3 - 2 * t);
};

/** 한 순간의 세기들. 앱의 level·swell·pourState와 같다. */
function timeline(s) {
  const linear = Math.min(1, Math.max(0, s / POUR));
  const progress = 1 - (1 - linear) ** 2;
  const front = smoothstep(0, 0.25, linear) * (1 - linear) ** 1.3;
  const level = smootherstep(0, 1.74, s) * (1 - smootherstep(FALL_START, FALL_START + FALL_LENGTH, s));
  const falling = s >= FALL_START;
  const swell = 1 - (1 - Math.min(1, Math.max(0, s / 1.45))) ** 2.2;
  return {
    progress,
    front,
    envelope: falling ? level : swell,
    alpha: falling ? level : smoothstep(0, 0.12, s),
  };
}

export const EDGE_DURATION = FALL_START + FALL_LENGTH;

/**
 * `canvas`는 무대와 같은 점 크기로 놓인다. `size`는 무대 점 크기, `origin`은 노치 아래 가운데.
 * WebGL이 없으면 아무것도 그리지 않는다.
 */
export function createEdge(canvas) {
  const gl = canvas.getContext('webgl', { premultipliedAlpha: true, alpha: true, antialias: false });
  if (!gl) return { play() {}, stop() {}, resize() {} };
  const compile = (type, source) => {
    const shader = gl.createShader(type);
    gl.shaderSource(shader, source);
    gl.compileShader(shader);
    if (!gl.getShaderParameter(shader, gl.COMPILE_STATUS)) console.warn('edge shader', gl.getShaderInfoLog(shader));
    return shader;
  };
  const program = gl.createProgram();
  gl.attachShader(program, compile(gl.VERTEX_SHADER, VERTEX));
  gl.attachShader(program, compile(gl.FRAGMENT_SHADER, FRAGMENT));
  gl.linkProgram(program);
  if (!gl.getProgramParameter(program, gl.LINK_STATUS)) return { play() {}, stop() {}, resize() {} };
  gl.useProgram(program);
  const buffer = gl.createBuffer();
  gl.bindBuffer(gl.ARRAY_BUFFER, buffer);
  gl.bufferData(gl.ARRAY_BUFFER, new Float32Array([-1, -1, 1, -1, -1, 1, 1, 1]), gl.STATIC_DRAW);
  const aPos = gl.getAttribLocation(program, 'aPos');
  gl.enableVertexAttribArray(aPos);
  gl.vertexAttribPointer(aPos, 2, gl.FLOAT, false, 0, 0);
  const u = {};
  for (const name of ['uSize', 'uOrigin', 'uRadius', 'uProgress', 'uFront', 'uEnvelope', 'uAlpha', 'uRim', 'uPrism', 'uTint']) {
    u[name] = gl.getUniformLocation(program, name);
  }

  let size = [1, 1];
  let origin = [0, 0];
  let frame = 0;
  let began = 0;
  let tool = null;
  let fadeFrom = null;

  const clear = () => {
    gl.clearColor(0, 0, 0, 0);
    gl.clear(gl.COLOR_BUFFER_BIT);
  };

  const render = (now) => {
    const s = (now - began) / 1000;
    let t = timeline(s);
    if (fadeFrom) {
      // 장면을 벗어나면 그 자리에서 빠르게 식는다
      const k = Math.max(0, 1 - (now - fadeFrom.at) / 350);
      t = { ...fadeFrom.t, alpha: fadeFrom.t.alpha * k };
      if (k === 0) { stop(true); return; }
    } else if (s >= EDGE_DURATION) {
      stop(true);
      return;
    }
    gl.viewport(0, 0, canvas.width, canvas.height);
    gl.uniform2f(u.uSize, size[0], size[1]);
    gl.uniform2f(u.uOrigin, origin[0], origin[1]);
    gl.uniform1f(u.uRadius, 32);
    gl.uniform1f(u.uProgress, t.progress);
    gl.uniform1f(u.uFront, t.front);
    gl.uniform1f(u.uEnvelope, t.envelope);
    gl.uniform1f(u.uAlpha, t.alpha);
    gl.uniform1f(u.uRim, tool.rim ?? 1);
    gl.uniform1f(u.uPrism, tool.prism ? 1 : 0);
    gl.uniform3f(u.uTint, ...tool.rgb);
    clear();
    gl.drawArrays(gl.TRIANGLE_STRIP, 0, 4);
    frame = requestAnimationFrame(render);
    lastT = t;
  };
  let lastT = null;

  function stop(immediate = false) {
    if (!frame) return;
    if (!immediate && lastT) {
      fadeFrom = { at: performance.now(), t: lastT };
      return;
    }
    cancelAnimationFrame(frame);
    frame = 0;
    fadeFrom = null;
    clear();
  }

  return {
    /** 무대 점 크기와 화면에 보이는 배율. 선명하게 그리려고 실제 화소 수로 잡는다. */
    resize(width, height, scale, notchBottom = 38) {
      size = [width, height];
      origin = [width / 2, notchBottom];
      const dpr = Math.min(2, window.devicePixelRatio || 1);
      canvas.width = Math.max(1, Math.round(width * scale * dpr));
      canvas.height = Math.max(1, Math.round(height * scale * dpr));
    },
    play(next) {
      tool = next;
      fadeFrom = null;
      began = performance.now();
      if (!frame) frame = requestAnimationFrame(render);
    },
    stop,
    get playing() { return Boolean(frame) && !fadeFrom; },
  };
}
