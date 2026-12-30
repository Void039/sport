// v1.5 文档一致性与设计反例。运行 node docs/06-设计规则复算.mjs。
// 无外部依赖。只读本地文件，不模拟相机、写盘、同步、声学延迟或实际测量精度。
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'

const read = file => readFileSync(new URL(file, import.meta.url), 'utf8').replaceAll('\r\n', '\n')
const prd = read('01-PRD-功能需求与清单矩阵.md')
const spec = read('02-技术架构与核心算法规范.md')
const plan = read('06-验收计划与评审跟踪.md')
const historic = read('./archive/v1.3/02-技术架构与核心算法规范.md')
const near = (x, y, delta = 1e-9) => assert.ok(Math.abs(x - y) <= delta, [x, y].join(' != '))
const ids = text => (text.match(/\bF\d+\.\d+[a-z]?\b/g) ?? []).sort()
const rows = prd.split('\n').filter(x => /^\| \*\*F\d/.test(x))
assert.equal(rows.length, 46)
assert.equal(new Set(rows.map(x => x.split('|')[1])).size, 46)
for (const [i, count] of [16, 23, 7].entries()) {
  const expected = rows.filter(r => r.split('|')[4].replaceAll('*', '').trim() === 'P' + i)
    .map(r => r.split('|')[1].replaceAll('*', '').trim()).sort()
  const actual = ids(spec.split('\n').find(r => r.startsWith('| **Phase ' + (i + 1))))
  assert.equal(expected.length, count)
  assert.deepEqual(actual, expected)
  if (i === 0) assert.deepEqual(ids(prd.split('\n').find(r => r.startsWith('F1.1、'))), expected)
}
assert.match(prd, /15 kg 或最重有效负荷的 20%/)
assert.match(spec, /spanG >= 15000 OR 5 \* spanG >= maxG/)
assert.match(spec, /按深度分档/)
assert.match(spec, /δ=0\.5/)
assert.match(spec, /lvp_profiles\.csv/)
assert.match(prd, /至少 3 个不同正附加负荷/)
assert.match(prd, /七张/)
assert.match(prd, /蓝牙单列/)
assert.match(plan, /R5-B1 推进段相位分支/)
assert.match(prd, /工程回归[\s\S]*小范围内部测试/)
assert.equal((plan.match(/^\| R[34]-B\d/gm) ?? []).length, 7)
assert.deepEqual([...plan.matchAll(/^\| E(\d{2}) /gm)].map(m => +m[1]), Array.from({ length: 12 }, (_, i) => i + 1))
console.log('清单与评审：46 项分期一致，7 个阻断项和 12 项工程用例均存在。')

// E01、E02：原始刻度不因裁剪、精度压缩或局部重新选段而改变。
for (const [base, hz] of [[262144, 60], [86400, 240]]) {
  const timescale = 60000n
  const origin = BigInt(base) * timescale
  const ticks = [1, 2].map(i => origin + BigInt(i) * timescale / BigInt(hz))
  assert.equal(ticks[1] - ticks[0], timescale / BigInt(hz))
  const actualTrimStart = ticks[0]
  assert.equal(ticks[1] - actualTrimStart + actualTrimStart, ticks[1])
}
const canTrim = ({ reviewed, bounded, valid, shared, enabled }) =>
  reviewed && bounded && valid && !shared && enabled
const ready = { reviewed: true, bounded: true, valid: true, shared: false, enabled: true }
assert.ok(canTrim(ready))
for (const key of Object.keys(ready)) assert.ok(!canTrim({ ...ready, [key]: !ready[key] }))

// E03：相邻状态帧的中点。相邻事件都取中点，等时帧时公共半帧相消。
const g = 9.80665
const event = n => (n - 0.5) / 240
function jump(to, ld, td = null) {
  if (!(to < ld) || (td != null && !(td < to))) return null
  const flight = event(ld) - event(to)
  const height = g * flight ** 2 / 8
  const contact = td == null ? null : event(to) - event(td)
  return { height, contact, rsi: contact == null ? null : height / contact }
}
near(jump(136, 256, 100).rsi, 2.04305208333)
near(jump(137, 256, 100).rsi, 1.95484192919)
assert.equal(jump(136, 256).rsi, null)
assert.equal(jump(136, 256, 136), null)
assert.equal(jump(256, 136), null)
const trials = [1, 2, 3].map(id => ({ id, assetID: 'shared', start: id * 500, end: id * 500 + 400 }))
const kept = trials.filter(t => t.id !== 2)
assert.equal(kept.length, 2)
assert.equal(new Set(kept.map(t => t.assetID)).size, 1)
assert.ok(kept[0].end <= kept[1].start)
// 连续跳只保存一份触地时间。上次落地与下次首次接触使用同一事件 ID。
const marks = new Map([['takeoff', 136], ['common', 256], ['nextTakeoff', 292], ['land', 412]])
const consecutive = [
  { to: 'takeoff', ld: 'common' },
  { td: 'common', to: 'nextTakeoff', ld: 'land' }
]
const results = () => consecutive.map(t => jump(marks.get(t.to), marks.get(t.ld), marks.get(t.td)))
const oldScores = results()
marks.set('common', 257)
const newScores = results()
assert.ok(newScores[0].height > oldScores[0].height)
assert.ok(newScores[1].contact < oldScores[1].contact)
near(newScores[0].height, jump(136, 257).height)
near(newScores[1].contact, 35 / 240)
console.log('时间和试跳：源刻度、裁剪前提、共用资产和 DJ 的事件次序通过示例检查。')

// E04：两种深度的同面标尺都能还原同一速度，跨面复用会失败。
const scale = z => z / 1280
for (const z of [3, 2.8]) near(0.90 * 1280 / z * scale(z), 0.90)
assert.ok(0.90 * 1280 / 2.8 * scale(3) - 0.90 > 0.05)
near(80 * 6 / 8, 60)
assert.ok(100 / Math.SQRT2 * 6 / 8 * 1280 / 3000 < 24)

// E05：推进段按深度分档（v1.5）。B2 波形核对采样相位与分数帧率，高斯失重扫描核对分档稳定性。
// phase 表示向心起点相对网格的偏移。独立核对滤波系数，不推断相机误差。
const taps = [-1, 0, 9, 16, 9, 0, -1].map(x => x / 32)
const fir = (sample, n) => taps.reduce((sum, w, i) => sum + w * sample(n + i - 3), 0)
const gain = f => Math.abs(fir(n => Math.cos(2 * Math.PI * n * f / 120), 0))
near(gain(0), 1)
assert.ok(gain(7) > 0.995 && gain(53) < 0.005)
const fc = 60 / Math.PI * Math.atan(Math.tan(7 * Math.PI / 60) / (Math.SQRT2 - 1) ** 0.25)
near(fc, 8.5235234878)
// 直接用数字二阶节系数在 7 Hz 处求 |H|²，验证双程响应。
const k = Math.tan(Math.PI * fc / 60)
const norm = 1 / (1 + Math.SQRT2 * k + k * k)
const b0 = k * k * norm
const b = [b0, 2 * b0, b0], a = [1, 2 * (k * k - 1) * norm, (1 - Math.SQRT2 * k + k * k) * norm]
function power(coeff, f) {
  const response = trig => coeff.reduce((s, c, i) => s + c * trig(i * 2 * Math.PI * f / 60), 0)
  return response(Math.cos) ** 2 + response(Math.sin) ** 2
}
near(power(b, 7) / power(a, 7), 1 / Math.SQRT2)
const step = 1 / 60
const duration = 0.4
// 按规范结算链求滤波加速度：12 点奇反射延拓，每程以首值稳态初始化。
function filtPass(x) {
  const H0 = (b0 + b[1] + b[2]) / (1 + a[1] + a[2]), c = x[0]
  let z1 = (b[2] - a[2] * H0) * c, z0 = (b[1] - a[1] * H0) * c + z1
  const y = new Array(x.length)
  for (let n = 0; n < x.length; n++) {
    const yn = b0 * x[n] + z0
    z0 = b[1] * x[n] - a[1] * yn + z1
    z1 = b[2] * x[n] - a[2] * yn
    y[n] = yn
  }
  return y
}
function filtfilt(y) {
  const pad = 12, N = y.length, xp = new Array(N + 2 * pad)
  for (let i = 0; i < pad; i++) { xp[pad - 1 - i] = 2 * y[0] - y[i + 1]; xp[pad + N + i] = 2 * y[N - 1] - y[N - 2 - i] }
  for (let i = 0; i < N; i++) xp[pad + i] = y[i]
  const fwd = filtPass(xp).slice(pad, pad + N)
  return filtPass(fwd.slice().reverse()).reverse()
}
const i0 = -10, i1 = Math.ceil((duration + 0.17) / step)
// classify：数组下标 j 对应网格时间 (i0+j)*step，向心段为 [jStart, jEnd]。规则见技术规范 §2.1 第 4 步。
function classify(S, jStart, jEnd) {
  let pcv = -Infinity, jPeak = jStart
  for (let j = jStart; j <= jEnd; j++) if (S.v[j] > pcv) { pcv = S.v[j]; jPeak = j }
  if (pcv < 0.50) return { state: 'fallback', end: (i0 + jEnd) * step }
  let aMin = 0, jMin = -1
  for (let j = jPeak; j <= jEnd; j++) if (Number.isFinite(S.acc[j]) && S.acc[j] < aMin) { aMin = S.acc[j]; jMin = j }
  if (aMin >= -g) return { state: 'fallback', end: (i0 + jEnd) * step }
  if (aMin >= -g - 0.5) return { state: 'degraded', end: (i0 + jEnd) * step }
  let s = jMin
  while (s - 1 > jPeak && S.acc[s - 1] < -g) s--
  const t0 = (i0 + s - 1) * step
  const enter = t0 + step * (-g - S.acc[s - 1]) / (S.acc[s] - S.acc[s - 1])
  return { state: 'prop', end: enter }
}
function settle(y, phase) {
  const yf = filtfilt(y), v = new Array(y.length).fill(NaN), acc = new Array(y.length).fill(NaN)
  for (let j = 1; j < y.length - 1; j++) {
    v[j] = (yf[j + 1] - yf[j - 1]) / (2 * step)
    acc[j] = (yf[j + 1] - 2 * yf[j] + yf[j - 1]) / (step * step)
  }
  const S = { yf, v, acc }
  const jStart = Math.ceil(phase - i0 - 1e-9), jEnd = Math.floor(phase + duration / step - i0 + 1e-9)
  const r = classify(S, jStart, jEnd)
  const at = t => { const q = t / step + phase - i0, i = Math.floor(q + 1e-9), f = q - i; return S.yf[i] + f * (S.yf[i + 1] - S.yf[i]) }
  return { ...r, mpv: (at(r.end) - at(0)) / r.end }
}
const pos = t => 2 / Math.PI * (t - Math.sin(5 * Math.PI * t) / (5 * Math.PI))
function b2(hz, phase) {
  const nominal = Math.round(hz)
  const sample = kk => pos(kk / hz - phase * step)
  const aligned = i => { const index = i * hz / nominal, left = Math.floor(index); return sample(left) + (index - left) * (sample(left + 1) - sample(left)) }
  const low120 = i => nominal === 240 ? fir(aligned, 2 * i) : aligned(i)
  const grid = i => nominal === 60 ? aligned(i) : fir(low120, 2 * i)
  const y = []
  for (let i = i0; i <= i1; i++) y.push(grid(i))
  return settle(y, phase)
}
for (let p = 0; p < 100; p++) {
  const r = b2(60, p / 100)
  // B2 的失重深度贴近 -g：允许回退或不确定带，任何分支都不得给出推进终点。
  assert.ok(r.state !== 'prop')
  near(r.end, duration)
  near(r.mpv, 2 / Math.PI, 0.01)
  for (const hz of [120, 60000 / 1001, 120000 / 1001, 240, 240000 / 1001]) {
    const fr = b2(hz, p / 100)
    assert.ok(fr.state !== 'prop')
    near(fr.end, duration)
    near(fr.mpv, r.mpv, 0.01)
  }
}
// 高斯失重扫描：基线向心峰值 1.0 m/s、时长 0.4 s，在 t=0.34 s 叠加深度 depth、宽度 30 ms 的负加速度凹陷。
const baseAcc = t => t <= 0 || t >= duration ? 0 : Math.PI / duration * Math.cos(Math.PI * t / duration)
function dipY(depth, sw = 0.030) {
  const N = 20000, h = duration / N, ys = new Float64Array(N + 1), vs = new Float64Array(N + 1)
  for (let i = 0; i < N; i++) {
    const t = i * h, acc = baseAcc(t) - depth * Math.exp(-((t - 0.34) ** 2) / (2 * sw * sw))
    const v1 = vs[i] + acc * h
    ys[i + 1] = ys[i] + (vs[i] + v1) / 2 * h
    vs[i + 1] = v1
  }
  return t => { if (t <= 0) return 0; if (t >= duration) return ys[N]; const q = t / h, i = Math.floor(q); return ys[i] + (q - i) * (ys[i + 1] - ys[i]) }
}
const sdOf = xs => Math.sqrt(xs.reduce((s, x) => s + (x - xs.reduce((a, b2) => a + b2, 0) / xs.length) ** 2, 0) / xs.length)
function sweep(depth) {
  const yOf = dipY(depth), states = new Set(), mpvs = [], ends = []
  for (let p = 0; p < 100; p++) {
    const y = []
    for (let i = i0; i <= i1; i++) y.push(yOf((i - p / 100) * step))
    const r = settle(y, p / 100)
    states.add(r.state); mpvs.push(r.mpv); ends.push(r.end)
  }
  return { states, sdMpv: sdOf(mpvs), sdEnd: sdOf(ends) }
}
const sweeps = {}
for (const depth of [0, 1.5, 2.5, 3.0, 3.5, 3.75, 4.0, 5.0, 7.0]) {
  sweeps[depth] = sweep(depth)
  // 任一深度都不得同时出现回退与推进两种有效分支（degraded 不是有效分支，允许与两者并存）。
  assert.ok(!(sweeps[depth].states.has('fallback') && sweeps[depth].states.has('prop')), 'depth ' + depth)
}
for (const depth of [0, 1.5, 2.5, 3.0]) assert.ok(!sweeps[depth].states.has('prop'), '浅失重不得推进 ' + depth)
assert.ok([3.0, 3.5, 3.75].some(d => sweeps[d].states.size === 1 && sweeps[d].states.has('degraded')), '不确定带未出现')
for (const depth of [4.0, 5.0, 7.0]) {
  const r = sweeps[depth]
  assert.ok(r.states.size === 1 && r.states.has('prop'), '深失重应推进 ' + depth)
  assert.ok(r.sdMpv <= 0.01 && r.sdEnd <= 0.005, '推进分支相位稳定性 ' + depth)
}
// 基线（无凹陷）的 MPV 即 MCV。
for (const p of [0, 0.37, 0.73]) {
  const y = []; for (let i = i0; i <= i1; i++) y.push(dipY(0)((i - p) * step))
  near(settle(y, p).mpv, 2 / Math.PI, 0.01)
}
console.log('同面标定和推进段：B2 与深度扫描各 100 相位无分支混合，不确定带与推进稳定性、抗混叠、双程 7 Hz 通过。')

// E06：tick 是独立时钟事件，空回调及只有预测都不会重置计时。
function alerts(events) {
  let trustedAt = 0, candidates = 0, lost = false, sounded = false
  const raised = []
  for (const [ms, confidence] of events) {
    if (ms - trustedAt > 500 && !sounded) {
      raised.push(ms)
      sounded = lost = true
    }
    if (confidence === 'tick') continue
    if (confidence == null || confidence < 0.5) {
      candidates = 0
      lost = true
    } else if (!lost || ++candidates >= 2) {
      trustedAt = ms
      lost = sounded = false
      candidates = 0
    }
  }
  return raised
}
assert.deepEqual(alerts([[200, 0.4], [500, 0.4], [501, 'tick'], [800, 0.4]]), [501])
assert.deepEqual(alerts([[500, 'tick'], [501, 'tick'], [900, 'tick']]), [501])
assert.deepEqual(alerts([[20, null], [480, 0.8], [501, 'tick'], [510, 0.8], [530, null], [1011, 'tick']]), [501, 1011])
const allowGap = (ms, keyPhase, sameCalibration) => ms <= 50 && !keyPhase && sameCalibration
assert.ok(allowGap(50, false, true))
assert.ok(!allowGap(51, false, true) && !allowGap(20, true, true) && !allowGap(20, false, false))

// E07：清洗后比较整数克。连续量在公式边界只消除浮点运算舍入误差。
const grams = (weight, unit = 'kg') => Math.round(weight * (unit === 'kg' ? 1000 : 453.59237))
const spanOK = (minG, maxG) => maxG - minG >= 15000 || 5 * (maxG - minG) >= maxG
for (const [min, max] of [[32, 40], [60, 75], [85, 100], [185, 200]]) {
  assert.ok(spanOK(grams(min), grams(max)))
  assert.ok(!spanOK(grams(min) + 1, grams(max)))
}
assert.equal(grams(100, 'lb'), grams(45.359))
const eps = 1e-9
function fit(rows, mvt = { type: 'MPV', value: 0.25 }, type = 'MPV', completed = 0) {
  const best = new Map()
  for (const [kg, speed] of rows) {
    if (speed == null || !Number.isFinite(speed) || speed <= 0) continue
    best.set(grams(kg), Math.max(speed, best.get(grams(kg)) ?? 0))
  }
  const points = []
  for (const [weight, speed] of [...best].sort((a, b) => b[0] - a[0])) {
    if (points.length && speed <= points.at(-1)[1] + 0.02 + eps) continue
    points.push([weight / 1000, speed])
  }
  if (points.length < 3) return 'tooFewLoads'
  const max = points[0][0]
  if (!spanOK(grams(points.at(-1)[0]), grams(max))) return 'insufficientSpan'
  const mean = f => points.reduce((sum, [x, y]) => sum + f(x, y), 0) / points.length
  const mx = mean(x => x), my = mean((_, y) => y)
  const a = mean((x, y) => (x - mx) * (y - my)) / mean(x => (x - mx) ** 2)
  const b = my - a * mx
  const r2 = 1 - mean((x, y) => (y - a * x - b) ** 2) / mean((_, y) => (y - my) ** 2)
  if (![a, b, r2].every(Number.isFinite)) return 'degenerate'
  if (r2 < 0.80 - eps) return 'poorFit'
  if (a < -0.025 - eps || a > -0.002 + eps) return 'badSlope'
  if (mvt?.type !== type || !(mvt.value > 0) || !Number.isFinite(mvt.value)) return 'missingMVT'
  const raw = (mvt.value - b) / a
  if (!Number.isFinite(raw) || raw <= 0) return 'badEstimate'
  if (raw < Math.max(completed, ...rows.map(r => r[0])) - eps) return 'belowCompletedLoad'
  if (raw >= 1.6 * max - eps) return 'extrapolationLimit'
  return raw
}
const ok = [[85, 0.65], [92.5, 0.575], [100, 0.50]]
near(fit(ok), 125)
near(fit([...ok, [85, 0.62], [100, null]]), 125)
near(fit([[32, 0.58], [36, 0.50], [40, 0.42]]), 48.5)
near(fit([[185, 0.65], [192.5, 0.575], [200, 0.50]]), 225)
assert.equal(fit([[60, 0.32], [80, 0.26], [100, 0.20]]), 'belowCompletedLoad')
assert.equal(fit([[60, 0.90], [80, 0.84], [100, 0.78]]), 'extrapolationLimit')
assert.equal(fit([[60, 0.75], [80, 0.65], [100, 0.55]]), 'extrapolationLimit')
assert.equal(fit([[80, 0.42], [90, 0.40], [100, 0.35]]), 'tooFewLoads')
assert.equal(fit([[60, 0.4], [80, 0.5], [100, 0.6]]), 'tooFewLoads')
assert.equal(fit([[86, 0.64], [93, 0.57], [100, 0.50]]), 'insufficientSpan')
assert.equal(fit(ok, { type: 'MCV', value: 0.25 }), 'missingMVT')
assert.equal(fit(ok, null), 'missingMVT')
assert.equal(fit(ok, undefined, 'MPV', 130), 'belowCompletedLoad')
assert.equal(fit(ok.slice(1)), 'tooFewLoads')
assert.equal(fit([[10, 1.1], [20, 0.7], [30, 0.3]]), 'badSlope')
assert.equal(fit([[60, 1.15], [80, 0.55], [100, 0.51]]), 'poorFit')
// E07 噪声注入：单次 MPV 噪声下最小跨度与宽跨度的出值率与 MAPE（每负荷 3 次取最快）。
// 真实关系 v = 1.39 − 0.008L，e1RM = 142.5 kg。验收含义见 E07 用例与第五轮 R5-I4。
const rng7 = (seed => () => (seed = (seed * 1664525 + 1013904223) >>> 0) / 4294967296)(20261230)
const gauss7 = () => { let u = 0; while (u === 0) u = rng7(); return Math.sqrt(-2 * Math.log(u)) * Math.cos(2 * Math.PI * rng7()) }
function noiseSweep(loads, sigma, runs = 4000) {
  const truth = (1.39 - 0.25) / 0.008
  let produced = 0, ape = 0
  for (let n = 0; n < runs; n++) {
    const rows = loads.map(L => [L, 1.39 - 0.008 * L + Math.max(...Array.from({ length: 3 }, () => gauss7() * sigma))])
    const r = fit(rows, { type: 'MPV', value: 0.25 }, 'MPV', Math.max(...loads))
    if (typeof r === 'number') { produced++; ape += Math.abs(r - truth) / truth }
  }
  return { rate: produced / runs, mape: ape / produced }
}
const tightNoise = noiseSweep([85, 92.5, 100], 0.04), wideNoise = noiseSweep([60, 80, 100], 0.04)
// 最小跨度在 0.04 m/s 噪声下大量拒测是已知特性：只要求可解释并如实报告，宽跨度对照必须可用。
assert.ok(tightNoise.rate > 0.35 && tightNoise.rate < 0.8, '最小跨度出值率 ' + tightNoise.rate)
assert.ok(wideNoise.rate >= 0.8, '宽跨度出值率 ' + wideNoise.rate)
assert.ok(tightNoise.mape <= 0.07 && wideNoise.mape <= 0.07, '噪声下 MAPE 超限')
console.log(`失锁和回归：超时与重捕、两种跨度、MVT、清洗及未截断的估值上下限通过。噪声出值率 最小跨度 ${(100 * tightNoise.rate).toFixed(0)}%、宽跨度 ${(100 * wideNoise.rate).toFixed(0)}%，MAPE ${(100 * tightNoise.mape).toFixed(1)}/${(100 * wideNoise.mape).toFixed(1)}%`)

// E08：逐次只看前缀。阈值比较不依赖显示舍入。
let best = 0, warningIndex = null
const losses = [0.5, 0.45, null, 0.60, 0.48].map((v, index) => {
  if (v == null) return null
  best = Math.max(best, v)
  const loss = 100 * (best - v) / best
  if (loss >= 20 - eps && warningIndex == null) warningIndex = index + 1
  return +loss.toFixed(6)
})
assert.deepEqual(losses, [0, 10, null, 0, 20])
assert.equal(warningIndex, 5)

// E12、X01、X06、X07：有效分母、四点协议、安装质量、力与长度单位。
function meetsCoverage(reference, detected, paired, valid) {
  return reference > 0 && detected > 0 && valid <= paired && paired <= Math.min(reference, detected)
    && paired / detected >= 0.95 && paired / reference >= 0.95 && valid / reference >= 0.90
}
assert.ok(!meetsCoverage(600, 300, 300, 300))
assert.ok(!meetsCoverage(300, 400, 300, 300))
assert.ok(!meetsCoverage(300, 300, 300, 269))
assert.ok(meetsCoverage(300, 300, 285, 270))
const loadsOK = loads => loads.every(x => Number.isFinite(x) && x >= 0)
  && loads.includes(0) && new Set(loads.map(x => grams(x))).size >= 4
assert.ok(!loadsOK([0, 10, 20, 20]) && !loadsOK([5, 10, 20, 30]))
assert.ok(loadsOK([0, 10, 20, 30]) && loadsOK([0, 10, 20, 30, 30]))
// 确保独立复算过的两行 Samozino 解析式与本版逐字相同。
const formula = text => text.split('\n').map(s => s.trim()).filter(s => /^\$\$(X |S_\{fv,)/.test(s))
assert.equal(formula(spec).length, 2)
assert.deepEqual(formula(spec), formula(historic))
near(70 * g, 686.4655)
near(100 * g, 980.665)
near(1800 / 0.1 / 1000, 18)
console.log('VL、覆盖率、SJ 点数、公式版本和单位通过示例检查。应用验收仍须独立执行。')
