#version 460 core
#include <flutter/runtime_effect.glsl>

// Lumi 双臂 / 手 / 哑铃：SDF 光线步进，移植自原型 lina-3d-ip.js 的 WebGL 片元着色器。
uniform vec2 uSize;
uniform float uLayerMode; // 0 = back（躺在背心袖口后），1 = front
uniform vec3 uShL;
uniform vec3 uElL;
uniform vec3 uWrL;
uniform vec3 uDbDirL;
uniform vec3 uShR;
uniform vec3 uElR;
uniform vec3 uWrR;
uniform vec3 uDbDirR;

out vec4 fragColor;

#define MAT_SKIN     1.0
#define MAT_DB_PLATE 2.0
#define MAT_DB_BAR   3.0

float smin(float a, float b, float k) {
  float h = clamp(0.5 + 0.5 * (b - a) / k, 0.0, 1.0);
  return mix(b, a, h) - k * h * (1.0 - h);
}

vec2 opU(vec2 a, vec2 b) {
  return (a.x < b.x) ? a : b;
}

float sdSphere(vec3 p, float r) {
  return length(p) - r;
}

float sdCapsule(vec3 p, vec3 a, vec3 b, float r) {
  vec3 pa = p - a, ba = b - a;
  float h = clamp(dot(pa, ba) / max(dot(ba, ba), 0.0001), 0.0, 1.0);
  return length(pa - ba * h) - r;
}

vec3 safeNorm(vec3 v) {
  float len = length(v);
  return (len > 0.0001) ? (v / len) : vec3(0.0, 0.0, 1.0);
}

float sdTaperCapsule(vec3 p, vec3 a, vec3 b, float ra, float rb) {
  vec3 pa = p - a, ba = b - a;
  float h = clamp(dot(pa, ba) / max(dot(ba, ba), 0.0001), 0.0, 1.0);
  return length(pa - ba * h) - mix(ra, rb, h);
}

float sdRoundCyl(vec3 p, vec3 c, vec3 axis, float rad, float halfLen, float bevel) {
  vec3 q = p - c;
  float proj = dot(q, axis);
  vec3 perp = q - axis * proj;
  float rDist = sqrt(dot(perp, perp) + 0.00001);
  vec2 d = abs(vec2(rDist, proj)) - vec2(max(0.001, rad - bevel), max(0.001, halfLen - bevel));
  return length(max(d, 0.0)) + min(max(d.x, d.y), 0.0) - bevel;
}

vec2 sdHandAndDumbbell(vec3 p, vec3 el, vec3 wr, vec3 dbAxis) {
  vec3 ax = safeNorm(dbAxis);
  vec3 dbCenter = wr + vec3(0.0, 0.0, 0.024);

  float dBar    = sdRoundCyl(p, dbCenter, ax, 0.030, 0.135, 0.008);
  float dPlateA = sdRoundCyl(p, dbCenter + ax * 0.118, ax, 0.088, 0.042, 0.022);
  float dPlateB = sdRoundCyl(p, dbCenter - ax * 0.118, ax, 0.088, 0.042, 0.022);
  float dPlates = min(dPlateA, dPlateB);

  vec2 dbRes = (dBar < dPlates - 0.003)
    ? vec2(dBar, MAT_DB_BAR)
    : vec2(min(dBar, dPlates), MAT_DB_PLATE);

  float dPalm = sdSphere(p - wr, 0.064);
  for (int i = 0; i < 4; i++) {
    float fi = (float(i) - 1.5) * 0.028;
    vec3 fPos = dbCenter + ax * fi + vec3(0.0, -0.006, 0.030);
    dPalm = smin(dPalm, sdCapsule(p, fPos - vec3(0.0, 0.020, 0.008), fPos + vec3(0.0, 0.020, 0.006), 0.018), 0.008);
  }

  return opU(vec2(dPalm, MAT_SKIN), dbRes);
}

vec2 mapArms(vec3 p) {
  float dUpperL = sdTaperCapsule(p, uShL, uElL, 0.065, 0.058);
  float dForeL  = sdTaperCapsule(p, uElL, uWrL, 0.058, 0.054);
  vec2 armL = opU(vec2(smin(dUpperL, dForeL, 0.028), MAT_SKIN), sdHandAndDumbbell(p, uElL, uWrL, uDbDirL));

  float dUpperR = sdTaperCapsule(p, uShR, uElR, 0.065, 0.058);
  float dForeR  = sdTaperCapsule(p, uElR, uWrR, 0.058, 0.054);
  vec2 armR = opU(vec2(smin(dUpperR, dForeR, 0.028), MAT_SKIN), sdHandAndDumbbell(p, uElR, uWrR, uDbDirR));

  return opU(armL, armR);
}

vec3 calcNormal(vec3 p) {
  const float h = 0.0020;
  const vec2 k = vec2(1.0, -1.0);
  return safeNorm(
    k.xyy * mapArms(p + k.xyy * h).x +
    k.yyx * mapArms(p + k.yyx * h).x +
    k.yxy * mapArms(p + k.yxy * h).x +
    k.xxx * mapArms(p + k.xxx * h).x
  );
}

void main() {
  vec2 fc = FlutterFragCoord().xy;
  // 与 WebGL 的 NDC 一致：x 向右，y 向上，范围 -1..1
  vec2 vUv = vec2(2.0 * fc.x / uSize.x - 1.0, 1.0 - 2.0 * fc.y / uSize.y);

  vec3 ro = vec3(0.0, 0.0, 4.2);
  vec3 rd = normalize(vec3(vUv, -4.2));

  float t = 3.0;
  float tMax = 5.2;
  float mat = 0.0;
  bool hit = false;

  for (int i = 0; i < 40; i++) {
    vec3 pos = ro + rd * t;
    vec2 h = mapArms(pos);
    if (h.x < 0.0015) {
      mat = h.y;
      hit = true;
      break;
    }
    t += h.x * 0.92;
    if (t > tMax) break;
  }

  if (!hit) {
    fragColor = vec4(0.0);
    return;
  }

  vec3 pos = ro + rd * t;

  float frontMask = smoothstep(0.035, 0.085, pos.z);
  float layerAlpha = (uLayerMode < 0.5) ? (1.0 - frontMask) : frontMask;
  if (layerAlpha <= 0.005) {
    fragColor = vec4(0.0);
    return;
  }

  vec3 nor = calcNormal(pos);
  vec3 viewDir = -rd;

  vec3 keyDir  = normalize(vec3(-0.32, 0.68, 0.82));
  vec3 fillDir = normalize(vec3( 0.55, -0.15, 0.78));
  float wrapKey  = clamp((dot(nor, keyDir) + 0.58) / 1.58, 0.0, 1.0);
  float wrapFill = clamp((dot(nor, fillDir) + 0.65) / 1.65, 0.0, 1.0);
  float fresnel  = pow(clamp(1.0 - dot(nor, viewDir), 0.0, 1.0), 2.3);

  vec3 col = vec3(1.0);
  if (mat == MAT_SKIN) {
    vec3 cShadow = vec3(0.855, 0.722, 0.658);
    vec3 cMid    = vec3(0.924, 0.814, 0.755);
    vec3 cHigh   = vec3(0.968, 0.902, 0.870);
    col = mix(cShadow, cMid, smoothstep(0.15, 0.62, wrapKey));
    col = mix(col, cHigh, smoothstep(0.62, 0.96, wrapKey));
    col += vec3(0.96, 0.92, 0.90) * fresnel * 0.08;
  } else if (mat == MAT_DB_PLATE) {
    vec3 bShadow = vec3(0.268, 0.448, 0.725);
    vec3 bMid    = vec3(0.365, 0.568, 0.842);
    vec3 bHigh   = vec3(0.495, 0.688, 0.938);
    col = mix(bShadow, bMid, smoothstep(0.12, 0.58, wrapKey));
    col = mix(col, bHigh, smoothstep(0.58, 0.95, wrapKey));
    vec3 hVec = normalize(keyDir + viewDir);
    col += vec3(0.85, 0.92, 1.0) * pow(clamp(dot(nor, hVec), 0.0, 1.0), 26.0) * 0.14;
    col += vec3(0.75, 0.86, 1.0) * wrapFill * 0.06;
  } else {
    col = mix(vec3(0.24, 0.42, 0.70), vec3(0.42, 0.62, 0.88), wrapKey);
  }

  float distSh = min(length(pos - uShL), length(pos - uShR));
  col *= mix(0.91, 1.0, smoothstep(0.02, 0.13, distSh));

  vec3 finalCol = clamp(col, 0.0, 1.0);
  fragColor = vec4(finalCol * layerAlpha, layerAlpha);
}
