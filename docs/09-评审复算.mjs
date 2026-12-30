// 第七轮评审复算。运行 node docs/09-评审复算.mjs。无外部依赖，只用合成输入，不代表真机结果。
// 结算链按技术规范 v1.6 §2.1 第 3 节实现：60 Hz 网格、12 点奇反射、双程 7 Hz、中心差分。
import assert from 'node:assert/strict'

const g = 9.80665, step = 1 / 60
const fc = 60 / Math.PI * Math.atan(Math.tan(7 * Math.PI / 60) / (Math.SQRT2 - 1) ** 0.25)
const k = Math.tan(Math.PI * fc / 60), norm = 1 / (1 + Math.SQRT2 * k + k * k), b0 = k * k * norm
const b = [b0, 2 * b0, b0], a = [1, 2 * (k * k - 1) * norm, (1 - Math.SQRT2 * k + k * k) * norm]
function pass(x) {
  const c = x[0]
  let z1 = (b[2] - a[2]) * c, z0 = (b[1] - a[1]) * c + z1
  return x.map(xn => { const yn = b0 * xn + z0; z0 = b[1] * xn - a[1] * yn + z1; z1 = b[2] * xn - a[2] * yn; return yn })
}
function filtfilt(y) {
  const pad = 12, N = y.length, xp = new Array(N + 2 * pad)
  for (let i = 0; i < pad; i++) { xp[pad - 1 - i] = 2 * y[0] - y[i + 1]; xp[pad + N + i] = 2 * y[N - 1] - y[N - 2 - i] }
  for (let i = 0; i < N; i++) xp[pad + i] = y[i]
  return pass(pass(xp).reverse()).reverse().slice(pad, pad + N)
}
let seed = 7
const uniform = () => { seed = seed + 0x6D2B79F5 | 0; let t = Math.imul(seed ^ seed >>> 15, 1 | seed); t = t + Math.imul(t ^ t >>> 7, 61 | t) ^ t; return ((t ^ t >>> 14) >>> 0) / 4294967296 }
const gauss = () => { let u = 0; while (!u) u = uniform(); return Math.sqrt(-2 * Math.log(u)) * Math.cos(2 * Math.PI * uniform()) }
const quantile = (xs, p) => { const s = [...xs].sort((x, y) => x - y); return s[Math.min(s.length - 1, Math.floor(p * s.length))] }
const sd = xs => { const m = xs.reduce((s, x) => s + x, 0) / xs.length; return Math.sqrt(xs.reduce((s, x) => s + (x - m) ** 2, 0) / xs.length) }

// 一次从静止起动的向心动作，顶端停顿 0.5 s 后下放。速度形状 x²(1−x)^q：q=1 末端急停，q=2 平缓锁定。行程 0.45 m。
function lift(V, q, ROM = 0.45) {
  const h = 1e-4, px = 2 / (2 + q), c = 1 / (px ** 2 * (1 - px) ** q)
  const T = ROM / (V * c * 2 / ((q + 1) * (q + 2) * (q + 3)))
  const vel = t => t < 1 ? 0 : t <= 1 + T ? V * c * ((t - 1) / T) ** 2 * (1 - (t - 1) / T) ** q
    : t < 1.5 + T ? 0 : t < 2.5 + T ? -ROM * Math.PI / 2 * Math.sin(Math.PI * (t - 1.5 - T)) : 0
  const n = Math.round((3.5 + T) / h), ys = new Float64Array(n + 1)
  for (let i = 0; i < n; i++) ys[i + 1] = ys[i] + (vel(i * h) + vel((i + 1) * h)) / 2 * h
  const yOf = t => { const u = Math.min(n - 1e-9, Math.max(0, t / h)), i = Math.floor(u); return ys[i] + (u - i) * (ys[i + 1] - ys[i]) }
  let coarse = 1 + T * px
  while (vel(coarse) > 0.04) coarse += h            // 粗终点：速度首次降到 0.04 m/s
  return { yOf, T, ts: 1, te: 1 + T, coarse }
}
// 取样窗口：从 0.3 s 起到粗终点后 tail，向上取到网格点。
function sample(w, tail, sigma) {
  const t0 = 0.3 + uniform() * step, n = Math.ceil((w.coarse + tail - t0) / step - 1e-9) + 1
  return { t0, y: Array.from({ length: n }, (_, i) => w.yOf(t0 + i * step) + sigma * gauss()) }
}
// rule = 'zero'：规范现行写法，起止各取锚点 ±120 ms 内最近的过零点。起点锚点直接给真实起点，对该规则有利。
// rule = 'threshold'：起点取峰值前最后一次上穿 0.04 m/s，终点取峰值后首次下穿 0.04 m/s。
function measure(y, t0, w, rule, delta = 0.5) {
  const N = y.length, yf = filtfilt(y), v = new Array(N).fill(NaN), acc = new Array(N).fill(NaN)
  for (let j = 1; j < N - 1; j++) { v[j] = (yf[j + 1] - yf[j - 1]) / (2 * step); acc[j] = (yf[j + 1] - 2 * yf[j] + yf[j - 1]) / step ** 2 }
  const T = j => t0 + j * step, cross = (j, level) => T(j) + step * (level - v[j]) / (v[j + 1] - v[j])
  let peak = 1
  for (let j = 1; j < N - 1; j++) if (v[j] > v[peak]) peak = j
  let ts = null, te = null
  if (rule === 'zero') {
    const nearest = (anchor, up) => {
      let found = null
      for (let j = 1; j < N - 2; j++) {
        if (!(up ? v[j] <= 0 && v[j + 1] > 0 : v[j] > 0 && v[j + 1] <= 0)) continue
        const t = cross(j, 0)
        if (Math.abs(t - anchor) <= 0.12 + 1e-12 && (found == null || Math.abs(t - anchor) < Math.abs(found - anchor))) found = t
      }
      return found
    }
    ts = nearest(w.ts, true); te = nearest(w.coarse, false)
  } else {
    for (let j = peak - 1; j >= 1 && ts == null; j--) if (v[j] <= 0.04 && v[j + 1] > 0.04) ts = cross(j, 0.04)
    for (let j = peak; j < N - 2 && te == null; j++) if (v[j] > 0.04 && v[j + 1] <= 0.04) te = cross(j, 0.04)
  }
  if (ts == null || te == null || !(te > ts)) return null
  const at = t => { const u = (t - t0) / step, i = Math.min(N - 2, Math.max(0, Math.floor(u + 1e-9))); return yf[i] + (u - i) * (yf[i + 1] - yf[i]) }
  let jMin = peak
  for (let j = peak; j <= Math.min(N - 2, Math.floor((te - t0) / step + 1e-9)); j++) if (acc[j] < acc[jMin]) jMin = j
  const branch = v[peak] < 0.5 ? 'low' : acc[jMin] >= -g ? 'fallback' : acc[jMin] >= -g - delta ? 'uncertain' : 'prop'
  return { mcv: (at(te) - at(ts)) / (te - ts), branch }
}

// 一、起止规则在噪声下的表现。每格 400 次，随机采样相位。
console.log('一、起止规则（顶端停顿、从静止起动，尾部 120 ms）')
console.log('噪声 | 末端 | 峰值速度 | 过零：不出值、MCV 离散、P5~P95 | 阈值：不出值、MCV 离散、P5~P95')
const summary = []
for (const sigma of [0.0002, 0.0005]) for (const q of [1, 2]) for (const V of [0.4, 0.8, 1.2]) {
  const w = lift(V, q), row = { sigma, q, V }
  for (const rule of ['zero', 'threshold']) {
    const xs = []
    let missing = 0
    for (let n = 0; n < 400; n++) { const s = sample(w, 0.12, sigma), r = measure(s.y, s.t0, w, rule); r ? xs.push(r.mcv) : missing++ }
    const mid = quantile(xs, 0.5)
    row[rule] = { missing: missing / 4, sd: 100 * sd(xs) / mid, p5: 100 * (quantile(xs, 0.05) / mid - 1), p95: 100 * (quantile(xs, 0.95) / mid - 1) }
  }
  summary.push(row)
  const f = r => `${r.missing.toFixed(0).padStart(3)}%  ${r.sd.toFixed(1)}%  ${r.p5.toFixed(1)}~+${r.p95.toFixed(1)}%`
  console.log(`${sigma * 1000} mm | ${q === 1 ? '急停' : '平缓'} | ${V.toFixed(1)} m/s | ${f(row.zero)} | ${f(row.threshold)}`)
}
for (const r of summary) {
  assert.equal(r.threshold.missing, 0)
  assert.ok(r.threshold.sd < 1.5, '阈值规则离散 ' + r.threshold.sd)
  assert.ok(r.zero.missing > 0 || r.zero.sd > 2 * r.threshold.sd, '过零规则应更差')
}
assert.ok(summary.some(r => r.zero.missing > 50), '平缓锁定的慢速动作多数没有过零点')

// 二、阈值规则下缩短尾部窗口。同一噪声序列，短窗口对比粗终点后 600 ms 的长窗口。
console.log('\n二、阈值规则下的尾部长度（噪声 0.5 mm，带宽 1.24 m/s²）')
for (const tail of [0.05, 4 / 60, 5 / 60, 0.12]) {
  let worst = 0, differ = 0, hard = 0, total = 0, missing = 0
  for (const q of [1, 2]) for (let V = 0.6; V <= 1.81; V += 0.2) {
    const w = lift(V, q)
    for (let n = 0; n < 60; n++) {
      const long = sample(w, 0.6, 0.0005), cut = Math.ceil((w.coarse + tail - long.t0) / step - 1e-9) + 1
      const A = measure(long.y.slice(0, cut), long.t0, w, 'threshold', 1.243), B = measure(long.y, long.t0, w, 'threshold', 1.243)
      total++
      if (!A || !B) { missing++; continue }
      worst = Math.max(worst, Math.abs(A.mcv / B.mcv - 1))
      if (A.branch !== B.branch) { differ++; if (A.branch !== 'uncertain' && B.branch !== 'uncertain') hard++ }
    }
  }
  console.log(`尾部 ${(tail * 1000).toFixed(0).padStart(3)} ms，对齐网格后最多等待 ${(tail * 1000 + 1000 * step).toFixed(0)} ms | MCV 最大差 ${(100 * worst).toFixed(2)}% | 分支不同 ${differ}/${total}，其中回退与推进互换 ${hard}，不出值 ${missing}`)
  if (tail >= 4 / 60 - 1e-9) { assert.ok(worst < 0.01); assert.equal(hard, 0); assert.equal(missing, 0) }
}

// 三、用运动段的滤波残差估计位移噪声。c 为白噪声经 (1 − 滤波) 后的标准差比例。
const impulse = filtfilt(Array.from({ length: 241 }, (_, i) => i === 120 ? 1 : 0))
const c = Math.sqrt(impulse.reduce((s, h, i) => s + ((i === 120 ? 1 : 0) - h) ** 2, 0))
console.log('\n三、残差估计噪声，比例 c = ' + c.toFixed(3))
for (const V of [0.5, 1.0, 1.6]) {
  const w = lift(V, 1), out = []
  for (const sigma of [0.0002, 0.0005, 0.001]) {
    const est = []
    for (let n = 0; n < 100; n++) {
      const s = sample(w, 1.2, sigma), yf = filtfilt(s.y), from = Math.floor((0.8 - s.t0) / step), to = Math.floor((w.te + 0.3 - s.t0) / step)
      est.push(sd(s.y.slice(from, to).map((y, i) => y - yf[from + i])) / c)
    }
    out.push(`${sigma * 1000}→${(1000 * est.reduce((p, x) => p + x, 0) / est.length).toFixed(2)}`)
    // 动作越快，真实信号漏进残差越多，估计偏大，方向保守。
    const ratio = est.reduce((p, x) => p + x, 0) / est.length / sigma
    assert.ok(ratio > 0.9 && (V > 1 || ratio < 1.3), '残差估计 ' + V + ' ' + ratio)
  }
  console.log(`峰值速度 ${V.toFixed(1)} m/s：真实噪声→估计（mm） ${out.join('  ')}`)
}

// 四、参考 MVT 取值不同对 e1RM 的影响。斜率取史密斯架全蹲的群体数据：40% 1RM 时 1.19 m/s，100% 时 0.32 m/s。
const slope = (1.19 - 0.32) / 0.6
console.log('\n四、MVT 相差 0.08 / 0.09 m/s 时 e1RM 相差 ' + [0.08, 0.09].map(d => (100 * d / slope).toFixed(1) + '%').join(' / ') + '（占 1RM 的比例）')

// 五、MPV 留空区间随带宽变宽。无噪声，逐档提高峰值速度，记录多数相位落入不确定带的 MCV 范围。
console.log('\n五、MPV 留空区间（末端急停，阈值规则）')
for (const delta of [0.5, 1.243, 2.486]) {
  const inside = []
  for (let V = 0.9; V <= 2.2; V += 0.02) {
    const w = lift(V, 1), rs = Array.from({ length: 8 }, () => { const s = sample(w, 0.12, 0); return measure(s.y, s.t0, w, 'threshold', delta) })
    if (rs.filter(r => r.branch === 'uncertain').length >= 4) inside.push(rs[0].mcv)
  }
  assert.ok(inside.length > 0)
  console.log(`带宽 ${delta.toFixed(2)} m/s²：MCV ${Math.min(...inside).toFixed(2)}–${Math.max(...inside).toFixed(2)} m/s`)
}
