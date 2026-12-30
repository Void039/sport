// v1.6 文档一致性与设计反例。运行 node docs/06-设计规则复算.mjs。
// 无外部依赖。只读本地文件，不模拟相机、写盘、同步、声学延迟或实际测量精度。
import assert from 'node:assert/strict'
import { existsSync, readFileSync } from 'node:fs'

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
assert.match(spec, /\\delta=\\max\(0\.5,\\,4\\sigma_a\)/)
assert.match(spec, /K=621\.6/)
for (const field of ['mpvQuality', 'propulsionBranch', 'velocityLossMetric', 'estimateGrade', 'setEndTick']) assert.ok(spec.includes('`' + field), field)
assert.match(spec, /VL 口径，\*\*默认 MCV\*\*/)
assert.match(spec, /lvp_profiles\.csv/)
assert.match(prd, /至少 3 个不同正附加负荷/)
assert.match(prd, /七张/)
assert.match(prd, /蓝牙单列/)
assert.match(plan, /R5-B1 推进段相位分支/)
assert.equal((plan.match(/^\| R6-B\d/gm) ?? []).length, 3)
// 当前文档之间的相对链接必须指向存在的文件，锚点必须存在。归档与历史报告不检查。
for (const [name, text] of [['../README.md', read('../README.md')], ['01-PRD-功能需求与清单矩阵.md', prd], ['02-技术架构与核心算法规范.md', spec], ['06-验收计划与评审跟踪.md', plan], ['08-第六轮设计评审报告.md', read('08-第六轮设计评审报告.md')]]) {
  const base = new URL(name, import.meta.url)
  for (const [, link] of text.matchAll(/\]\((\.{1,2}\/[^)\s]+)\)/g)) {
    const [path, anchor] = link.split('#'), url = new URL(path, base)
    assert.ok(existsSync(url), name + ' 链接失效 ' + link)
    if (anchor && !/^L\d+/.test(anchor)) assert.ok(readFileSync(url, 'utf8').includes('id="' + anchor + '"'), name + ' 锚点失效 ' + link)
  }
}
// R6-B1：延迟预算逐行相加不得超过 300 ms，尾部上下文须容纳 120 ms 对齐 60 Hz 网格后的等待。
const budget = [...spec.slice(spec.indexOf('| 端到端环节 |'), spec.indexOf('以上合计 300 ms')).matchAll(/\| (\d+) ms \|/g)].map(m => +m[1])
assert.equal(budget.length, 5)
assert.ok(budget.reduce((s, x) => s + x, 0) <= 300, '延迟预算 ' + budget)
assert.ok(budget[0] >= Math.floor(Math.ceil(0.120 * 60) / 60 * 1000), '尾部等待')
assert.match(prd, /工程回归[\s\S]*小范围内部测试/)
assert.equal((plan.match(/^\| R[34]-B\d/gm) ?? []).length, 7)
assert.deepEqual([...plan.matchAll(/^\| E(\d{2}) /gm)].map(m => +m[1]), Array.from({ length: 12 }, (_, i) => i + 1))
console.log('清单与评审：46 项分期一致，历轮阻断项和 12 项工程用例均存在，链接有效，延迟预算合计 ' + budget.reduce((s, x) => s + x, 0) + ' ms。')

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

// E05：推进段按深度分档。结算链按技术规范 §2.1 第 3 节实现，终点由过零搜索取得，不推断相机误差。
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
// 两程滤波全部结束后才去掉 12 点奇反射填充，每程以首值稳态初始化。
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
  assert.ok(N >= 13)
  for (let i = 0; i < pad; i++) { xp[pad - 1 - i] = 2 * y[0] - y[i + 1]; xp[pad + N + i] = 2 * y[N - 1] - y[N - 2 - i] }
  for (let i = 0; i < N; i++) xp[pad + i] = y[i]
  return filtPass(filtPass(xp).reverse()).reverse().slice(pad, pad + N)
}
// 静置位移噪声经滤波与二次差分后的放大系数 K，按单位冲激响应的平方和计算。
const impulse = filtfilt(Array.from({ length: 241 }, (_, i) => i === 120 ? 1 : 0))
const K = Math.sqrt(impulse.slice(1, -1).reduce((s, _, i) => s + ((impulse[i + 2] - 2 * impulse[i + 1] + impulse[i]) / step ** 2) ** 2, 0))
near(K, 621.6, 0.5)
const deltaOf = sigmaY => sigmaY > 0.001 ? null : Math.max(0.5, 4 * K * sigmaY)
near(deltaOf(0.0002), 0.5, 0.005)
near(deltaOf(0.0005), 1.243, 0.005)
assert.equal(deltaOf(0.0011), null)
// 首峰：突出量不足 0.05 m/s 的局部极大值不算，没有合格者取全段最大值。
function firstPeak(v, from, to) {
  let top = from
  for (let j = from; j <= to; j++) if (v[j] > v[top]) top = j
  for (let j = from + 1; j < top; j++) {
    if (!(v[j] > v[j - 1] && v[j] >= v[j + 1])) continue
    let low = v[j]
    for (let q = j + 1; q <= to && v[q] <= v[j]; q++) low = Math.min(low, v[q])
    if (v[j] - low >= 0.05) return j
  }
  return top
}
{
  const jitter = [0, 0.05, 0.04, 0.2, 0.6, 1, 0.5, 0], twin = [0, 0.5, 0.8, 0.6, 0.7, 0.9, 0.4, 0]
  assert.equal(firstPeak(jitter, 0, 7), 5)
  assert.equal(firstPeak(twin, 0, 7), 2)
}
// y 为网格位移，t0 为首个样本时刻。fixed 表示边界由人工给定，不移动。
function settle(y, t0, ts, te, { delta = 0.5, fixed = false } = {}) {
  const N = y.length, yf = filtfilt(y), v = new Array(N).fill(NaN), acc = new Array(N).fill(NaN)
  for (let j = 1; j < N - 1; j++) {
    v[j] = (yf[j + 1] - yf[j - 1]) / (2 * step)
    acc[j] = (yf[j + 1] - 2 * yf[j] + yf[j - 1]) / (step * step)
  }
  const T = j => t0 + j * step
  const crossing = (near0, up) => {
    let found = null
    for (let j = 1; j < N - 2; j++) {
      if (!(up ? v[j] <= 0 && v[j + 1] > 0 : v[j] > 0 && v[j + 1] <= 0)) continue
      const t = T(j) + step * -v[j] / (v[j + 1] - v[j])
      if (Math.abs(t - near0) <= 0.12 + 1e-12 && (found == null || Math.abs(t - near0) < Math.abs(found - near0) - 1e-12)) found = t
    }
    return found
  }
  if (!fixed) { ts = crossing(ts, true); te = crossing(te, false) }
  if (ts == null || te == null || !(te > ts)) return { state: 'review' }
  const at = t => { const q = (t - t0) / step, i = Math.min(N - 2, Math.max(0, Math.floor(q + 1e-9))); return yf[i] + (q - i) * (yf[i + 1] - yf[i]) }
  const from = Math.max(1, Math.ceil((ts - t0) / step - 1e-9)), to = Math.min(N - 2, Math.floor((te - t0) / step + 1e-9))
  let pcv = -Infinity
  for (let j = from; j <= to; j++) pcv = Math.max(pcv, v[j])
  const mcv = (at(te) - at(ts)) / (te - ts), base = { ts, te, mcv, pcv }
  // 静置噪声超过 1.0 mm：本标定段一律不输出 MPV。
  if (delta == null) return { ...base, state: 'noisy', end: null, mpv: null }
  if (pcv < 0.50) return { ...base, state: 'lowSpeed', end: te, mpv: mcv }
  let jMin = -1
  for (let j = firstPeak(v, from, to); j <= to; j++) if (jMin < 0 || acc[j] < acc[jMin]) jMin = j
  const aMin = acc[jMin]
  if (aMin >= -g) return { ...base, aMin, state: 'fallback', end: te, mpv: mcv }
  if (aMin >= -g - delta) return { ...base, aMin, state: 'degraded', end: null, mpv: null }
  let s = jMin
  while (acc[s - 1] < -g) s--
  const end = T(s - 1) + step * (-g - acc[s - 1]) / (acc[s] - acc[s - 1])
  return { ...base, aMin, state: 'prop', end, mpv: (at(end) - at(ts)) / (end - ts) }
}
const sdOf = xs => { const m = xs.reduce((s, x) => s + x, 0) / xs.length; return Math.sqrt(xs.reduce((s, x) => s + (x - m) ** 2, 0) / xs.length) }
let seed = 20261230
const uniform = () => { seed = seed + 0x6D2B79F5 | 0; let t = Math.imul(seed ^ seed >>> 15, 1 | seed); t = t + Math.imul(t ^ t >>> 7, 61 | t) ^ t; return ((t ^ t >>> 14) >>> 0) / 4294967296 }
const gauss = () => { let u = 0; while (!u) u = uniform(); return Math.sqrt(-2 * Math.log(u)) * Math.cos(2 * Math.PI * uniform()) }

// 一、B2 历史波形。末端速度与加速度同时为零，没有过零点，因此边界按人工给定处理，只核对分支。
const pos = t => 2 / Math.PI * (t - Math.sin(5 * Math.PI * t) / (5 * Math.PI))
const duration = 0.4, i0 = -10, i1 = Math.ceil((duration + 0.17) / step)
function b2(hz, phase) {
  const nominal = Math.round(hz)
  const sample = kk => pos(kk / hz - phase * step)
  const aligned = i => { const index = i * hz / nominal, left = Math.floor(index); return sample(left) + (index - left) * (sample(left + 1) - sample(left)) }
  const low120 = i => nominal === 240 ? fir(aligned, 2 * i) : aligned(i)
  const grid = i => nominal === 60 ? aligned(i) : fir(low120, 2 * i)
  return settle(Array.from({ length: i1 - i0 + 1 }, (_, n) => grid(i0 + n)), (i0 - phase) * step, 0, duration, { fixed: true })
}
let b2Degraded = 0
for (let p = 0; p < 100; p++) {
  const r = b2(60, p / 100)
  b2Degraded += r.state === 'degraded'
  for (const hz of [60, 120, 60000 / 1001, 120000 / 1001, 240, 240000 / 1001]) {
    const fr = b2(hz, p / 100)
    assert.ok(fr.state !== 'prop', 'B2 不得推进')
    if (fr.state === 'degraded') assert.ok(fr.mpv === null && fr.end === null && fr.mcv > 0, '不确定时 MPV 与推进终点须留空')
    near(fr.mcv, r.mcv, 0.01)
    near(fr.mcv, 2 / Math.PI, 0.01)
  }
}
assert.ok(b2Degraded >= 90, 'B2 多数相位应落入不确定带 ' + b2Degraded)

// 二、积分得到连续位移。速度曲线在向心前后都接离心段，端点真实过零。
function integrate(vel, t0, t1, h = 1e-4) {
  const n = Math.round((t1 - t0) / h), ys = new Float64Array(n + 1)
  for (let i = 0; i < n; i++) ys[i + 1] = ys[i] + (vel(t0 + i * h) + vel(t0 + (i + 1) * h)) / 2 * h
  return t => { const q = Math.min(n - 1e-9, Math.max(0, (t - t0) / h)), i = Math.floor(q); return ys[i] + (q - i) * (ys[i + 1] - ys[i]) }
}
// 实时窗口从本段起点取到粗终点后 120 ms，向上取到网格点。coarse 为速度首次 ≤0.04 m/s 的时刻。
function capture(yOf, start, coarse, phase, sigmaY = 0) {
  const t0 = start + phase * step, n = Math.ceil((coarse + 0.12 - t0) / step - 1e-9) + 1
  return [Array.from({ length: n }, (_, i) => yOf(t0 + i * step) + (sigmaY ? sigmaY * gauss() : 0)), t0]
}
const coarseEnd = (vel, from, to) => { let t = from; while (t < to && vel(t) > 0.04) t += 1e-4; return t }

// 高斯失重：基线向心峰值 1.0 m/s、时长 0.4 s，t=0.34 s 处叠加附加深度 depth、宽度 width 的凹陷。
function dip(depth, width) {
  const h = 1e-4, n = Math.round(duration / h), vs = new Float64Array(n + 1)
  const acc = t => Math.PI / duration * Math.cos(Math.PI * t / duration) - depth * Math.exp(-((t - 0.34) ** 2) / (2 * width * width))
  for (let i = 0; i < n; i++) vs[i + 1] = vs[i] + (acc(i * h) + acc((i + 1) * h)) / 2 * h
  const last = vs[n]
  const vel = t => t < 0 ? -0.4 * Math.sin(Math.PI * Math.min(1, -t)) : t <= duration ? vs[Math.min(n, Math.round(t / h))]
    : last * Math.exp(-(t - duration) / 0.2) - 0.3 * Math.sin(Math.PI * Math.min(1, t - duration))
  return { yOf: integrate(vel, -1, 1.2), coarse: coarseEnd(vel, 0.2, 0.5) }
}
const table = {}
for (const width of [0.015, 0.030]) for (let depth = 0; depth <= 7; depth += 0.25) {
  const w = dip(depth, width), states = {}, mpvs = {}
  for (let p = 0; p < 100; p++) {
    const r = settle(...capture(w.yOf, -0.8, w.coarse, p / 100), 0, w.coarse)
    states[r.state] = (states[r.state] ?? 0) + 1
    if (r.mpv != null) (mpvs[r.state] ??= []).push(r.mpv)
  }
  const key = width * 1000 + '/' + depth
  table[key] = states
  assert.ok(!states.review, '边界 ' + key)
  assert.ok(!(states.fallback && states.prop), '分支混合 ' + key + JSON.stringify(states))
  for (const [state, xs] of Object.entries(mpvs)) assert.ok(sdOf(xs) <= 0.01, '相位稳定性 ' + key + state + sdOf(xs))
}
for (const width of [15, 30]) {
  assert.equal(table[width + '/0'].fallback, 100)
  assert.equal(table[width + '/7'].prop, 100)
  assert.ok(Object.entries(table).some(([k, s]) => k.startsWith(width + '/') && s.degraded === 100), '不确定带未出现 ' + width)
}

// 三、噪声下的分支混合。向心速度为 V·x²(1−x) 归一化形状，V 扫过推进判定阈值。
function rep(V, T) {
  const shape = x => 6.75 * x * x * (1 - x), rom = V * T * 6.75 / 12
  const vel = t => t < 0 ? (t > -1 ? -rom * Math.PI / 2 * Math.sin(-Math.PI * t) : 0) : t <= T ? V * shape(t / T) : t < T + 1 ? -rom * Math.PI / 2 * Math.sin(Math.PI * (t - T)) : 0
  return { yOf: integrate(vel, -1.5, T + 1), coarse: coarseEnd(vel, T * 0.7, T) }
}
for (const V of [0.6, 0.9, 1.3]) {
  const w = rep(V, 0.45), input = capture(w.yOf, -1.4, w.coarse, 0.3)
  const noisy = settle(...input, 0, w.coarse, { delta: deltaOf(0.0011) }), normal = settle(...input, 0, w.coarse)
  assert.ok(noisy.mpv === null && noisy.mcv === normal.mcv, '噪声超限时只留空 MPV')
}
const minority = new Map()
for (const sigmaY of [0.0002, 0.0005, 0.001]) {
  let fixedWorst = 0, worst = 0
  for (let V = 0.90; V <= 1.40001; V += 0.02) {
    const w = rep(V, 0.45), count = { fixed: {}, adaptive: {} }
    for (let n = 0; n < 200; n++) {
      const [y, t0] = capture(w.yOf, -1.4, w.coarse, uniform(), sigmaY)
      for (const [name, delta] of [['fixed', 0.5], ['adaptive', deltaOf(sigmaY)]]) {
        const s = settle(y, t0, 0, w.coarse, { delta }).state
        count[name][s] = (count[name][s] ?? 0) + 1
      }
    }
    const less = c => 100 * Math.min(c.fallback ?? 0, c.prop ?? 0) / 200
    fixedWorst = Math.max(fixedWorst, less(count.fixed))
    worst = Math.max(worst, less(count.adaptive))
  }
  minority.set(sigmaY, [fixedWorst, worst])
  assert.ok(worst <= 5, '噪声混合 ' + sigmaY + ' ' + worst)
}
assert.ok(minority.get(0.0005)[0] > 5, '固定带宽的反例应超过 5%')

// 四、跨分支 VL。行程固定，每次减速 2%。MPV 口径会提前截停，默认的 MCV 口径不会。
const series = Array.from({ length: 8 }, (_, i) => {
  const k2 = 1 - 0.02 * i, w = rep(1.10 * k2, 0.45 / k2)
  return settle(...capture(w.yOf, -1.4, w.coarse, 0.3), 0, w.coarse)
})
function velocityLoss(values, threshold = 20) {
  let top = 0, hit = null
  const loss = values.map((v, i) => {
    if (v == null) return null
    top = Math.max(top, v)
    const x = 100 * (1 - v / top)
    if (x >= threshold - 1e-9 && hit == null) hit = i + 1
    return x
  })
  return { loss, hit }
}
assert.deepEqual([...new Set(series.map(r => r.state))], ['prop', 'degraded', 'fallback'])
const byMCV = velocityLoss(series.map(r => r.mcv)), byMPV = velocityLoss(series.map(r => r.mpv))
assert.equal(byMCV.hit, null)
assert.ok(byMPV.hit != null && byMPV.hit <= 8 && byMCV.loss[byMPV.hit - 1] < 13, 'MPV 口径应提前触发')
// 验收计划表中的固定序列。
const planRow = name => plan.split('\n').find(r => r.startsWith('| ' + name + ' | 0.')).split('|').slice(2, -1).map(x => x.trim() === '空' ? null : +x)
assert.equal(velocityLoss(planRow('MPV')).hit, 7)
assert.equal(velocityLoss(planRow('MCV')).hit, null)
console.log(`推进段：B2 有 ${b2Degraded}/100 相位落入不确定带，15/30 ms 扫描无分支混合。噪声 0.2/0.5/1.0 mm 时较少一侧占比，固定带宽最高 ${[...minority.values()].map(x => x[0]).join('/')}%，自适应带宽最高 ${[...minority.values()].map(x => x[1]).join('/')}%。跨分支序列 MPV 口径第 ${byMPV.hit} 次误触发，MCV 口径未触发。`)

// E06：结束候选。sizes 为每 10 ms 的速度，返回结算次数、播报次数和标记。
function count(vs, { eccentricFirst, h = 0.01 }) {
  let state = 'ready', y = 0, low = 0, top = 0, slow = 0, down = 0, up = 0, settled = null
  const reps = [], roms = []
  let spoken = 0
  const refROM = () => eccentricFirst ? 0.85 * (top - low) : roms.length ? 0.85 * [...roms].sort((p, q) => p - q)[Math.floor(roms.length / 2)] : 0
  for (const v of vs) {
    y += v * h
    down = v < -0.05 ? down + h : 0
    up = v > 0.05 ? up + h : 0
    if (state === 'ready' || state === 'ecc') {
      if (settled && up > 0 && settled.y - y < settled.rom / 2 && !eccentricFirst) {
        // 首次动作的补救：未下降到一半又继续上行，撤回并合并。
        reps.pop(); roms.pop(); low = settled.low; settled = null; state = 'con'; slow = 0
        reps.merged = true
        continue
      }
      if (settled && settled.y - y >= settled.rom / 2) settled = null
      if (state === 'ready' && down >= 0.06 - 1e-9) state = 'ecc'
      if (v <= 0 || up === h) low = Math.min(y, state === 'ecc' ? low : y)
      if (up >= 0.06 - 1e-9) { state = 'con'; slow = 0 }
    } else if (state === 'con') {
      slow = v <= 0.04 ? slow + h : 0
      if (slow >= 0.05 - 1e-9) {
        const rom = y - low
        if (rom >= 0.15 && rom >= refROM() - 1e-9) {
          reps.push('ok'); roms.push(rom); spoken++
          settled = { y, rom, low }; top = y; state = 'ready'
        } else state = 'stall'
      }
    } else if (state === 'stall') {
      if (v > 0.05) { state = 'con'; slow = 0 }
      if (down >= 0.06 - 1e-9) { reps.push('incomplete'); state = 'ecc'; low = y; top = Math.max(top, y) }
    }
  }
  return { ok: reps.filter(r => r === 'ok').length, incomplete: reps.filter(r => r === 'incomplete').length, spoken, merged: !!reps.merged }
}
const hold = (v, s) => Array(Math.round(s / 0.01)).fill(v)
const rest = hold(0, 0.4)
for (const pause of [0.1, 0.2, 0.4]) {
  // 先离心：下 0.5 m，上 0.3 m 后停顿，再上 0.2 m。只计 1 次，只播报 1 次。
  const squat = [...rest, ...hold(-0.5, 1), ...hold(0.3, 1), ...hold(0.01, pause), ...hold(0.2, 1), ...rest]
  assert.deepEqual(count(squat, { eccentricFirst: true }), { ok: 1, incomplete: 0, spoken: 1, merged: false })
  // 先向心首次动作：没有参考行程，允许先播报，再撤回合并。
  const pull = [...rest, ...hold(0.3, 1), ...hold(0.01, pause), ...hold(0.2, 1), ...rest, ...hold(-0.5, 1), ...rest]
  assert.deepEqual(count(pull, { eccentricFirst: false }), { ok: 1, incomplete: 0, spoken: 2, merged: true })
  // 先向心后续动作：已有参考行程，不提前结算。
  const clean = [...hold(0.5, 1), ...rest, ...hold(-0.5, 1), ...rest]
  const later = [...rest, ...clean, ...hold(0.3, 1), ...hold(0.01, pause), ...hold(0.2, 1), ...rest, ...hold(-0.5, 1), ...rest]
  assert.deepEqual(count(later, { eccentricFirst: false }), { ok: 2, incomplete: 0, spoken: 2, merged: false })
}
const fail = [...rest, ...hold(-0.5, 1), ...hold(0.3, 1), ...hold(0, 0.3), ...hold(-0.3, 1), ...rest]
assert.deepEqual(count(fail, { eccentricFirst: true }), { ok: 0, incomplete: 1, spoken: 0, merged: false })
const twice = [...rest, ...hold(-0.5, 1), ...hold(0.5, 1), ...hold(-0.5, 1), ...hold(0.5, 1), ...rest]
assert.equal(count(twice, { eccentricFirst: true }).ok, 2)
// 换组提示只看距末次动作的时长，与休息设定、静止和失锁无关。
const boundary = (idle, answered) => idle < 60 ? 'none' : answered || idle < 90 ? 'prompt' : 'stop'
assert.deepEqual([30, 59, 60, 89, 90, 170].map(s => boundary(s, false)), ['none', 'none', 'prompt', 'prompt', 'stop', 'stop'])
assert.equal(boundary(170, true), 'prompt')
console.log('计次：中段停顿、首次动作补救、失败下放、连续动作和换组提示通过示例检查。')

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
// E07 噪声注入：单次速度噪声下 3 点跨 15 kg、4 点跨 15 kg、4 点跨 30 kg 的出值率与 MAPE（每负荷 3 次取最快）。
// 真实关系 v = 1.39 − 0.008L，e1RM = 142.5 kg。验收含义见 E07 用例与第六轮 R6-I1。
const rng7 = (seed => () => (seed = (seed * 1664525 + 1013904223) >>> 0) / 4294967296)(20261230)
const gauss7 = () => { let u = 0; while (u === 0) u = rng7(); return Math.sqrt(-2 * Math.log(u)) * Math.cos(2 * Math.PI * rng7()) }
function noiseSweep(loads, sigma, runs = 10000) {
  const truth = (1.39 - 0.25) / 0.008
  let produced = 0, ape = 0
  for (let n = 0; n < runs; n++) {
    const rows = loads.map(L => [L, 1.39 - 0.008 * L + Math.max(...Array.from({ length: 3 }, () => gauss7() * sigma))])
    const r = fit(rows, { type: 'MPV', value: 0.25 }, 'MPV', Math.max(...loads))
    if (typeof r === 'number') { produced++; ape += Math.abs(r - truth) / truth }
  }
  return { rate: produced / runs, mape: ape / produced }
}
const tightNoise = noiseSweep([85, 92.5, 100], 0.04), denseNoise = noiseSweep([85, 90, 95, 100], 0.04), wideNoise = noiseSweep([70, 80, 90, 100], 0.04)
// 跨度只有 15 kg 时大量拒测是已知特性，加密负荷点不能改善。跨度 30% 的方案必须可用。
assert.ok(tightNoise.rate > 0.35 && tightNoise.rate < 0.8, '最小跨度出值率 ' + tightNoise.rate)
assert.ok(denseNoise.rate <= tightNoise.rate, '同跨度加密不应提高出值率')
assert.ok(wideNoise.rate >= 0.8, '跨度 30% 出值率 ' + wideNoise.rate)
assert.ok([tightNoise, denseNoise, wideNoise].every(x => x.mape <= 0.07), '噪声下 MAPE 超限')
// R6-B3：参考 MVT 只产生参考估值，不刷新纪录。数值取自技术规范动作表，每个参考值都要有出处链接。
const actions = spec.slice(spec.indexOf('| 动作 | 动作顺序 | 参考 MVT'), spec.indexOf('未单列口径的数值同时用于')).trim().split('\n').slice(2).map(r => r.split('|').map(x => x.trim()))
assert.equal(actions.length, 15)
assert.ok(actions.every(r => ['先离心', '先向心', '奥举'].includes(r[2])))
const reference = Object.fromEntries(actions.filter(r => /^(MCV )?0\.\d+/.test(r[3])).map(r => { assert.match(r[4], /https:/); return [r[1], r[3]] }))
assert.deepEqual(reference, { 颈后深蹲: '0.30', 平板卧推: '0.17', 传统硬拉: '0.33', 坐姿推举: '0.19', 俯卧划船: 'MCV 0.46，MPV 0.47' })
function publish(rows, personal, ref) {
  const value = personal ?? ref ?? null, result = fit(rows, value == null ? null : { type: 'MPV', value })
  return typeof result === 'number' ? { result, grade: personal != null ? 'formal' : 'reference', record: personal != null } : { result, grade: null, record: false }
}
assert.deepEqual(publish(ok, null, null), { result: 'missingMVT', grade: null, record: false })
assert.equal(publish(ok, null, 0.30).grade, 'reference')
assert.equal(publish(ok, null, 0.30).record, false)
assert.equal(publish(ok, 0.25, 0.30).record, true)
near(publish(ok, 0.25, 0.30).result, 125)
console.log(`失锁和回归：超时与重捕、两种跨度、MVT、清洗及未截断的估值上下限通过。噪声 0.04 m/s 时出值率，3 点跨 15 kg ${(100 * tightNoise.rate).toFixed(0)}%、4 点跨 15 kg ${(100 * denseNoise.rate).toFixed(0)}%、4 点跨 30 kg ${(100 * wideNoise.rate).toFixed(0)}%，MAPE ${[tightNoise, denseNoise, wideNoise].map(x => (100 * x.mape).toFixed(1)).join('/')}%`)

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
