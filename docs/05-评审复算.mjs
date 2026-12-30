// v1.3 设计评审复算。只读 Markdown，数值部分使用合成输入，不依赖 iOS 或第三方包。
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'

const g = 9.80665
const { abs, sqrt, sin, cos, PI } = Math
const near = (value, expected, tolerance = 1e-9) =>
  assert.ok(abs(value - expected) < tolerance, `${value} != ${expected}`)

// 仅核对功能 ID 和阶段。算法示例固定为评审当日规则，不从 Markdown 推断代码。
const read = file => readFileSync(new URL('./archive/v1.3/' + file, import.meta.url), 'utf8').split(/\r?\n/)
const prd = read('01-PRD-功能需求与清单矩阵.md')
const spec = read('02-技术架构与核心算法规范.md')
const ids = line => line.match(/\bF\d+\.\d+[a-z]?\b/g) ?? []
const features = prd.filter(s => s.startsWith('| **F')).map(s => {
  const [, id, , , priority] = s.replaceAll('*', '').split('|').map(x => x.trim())
  return { id, priority }
})
assert.equal(features.length, 46)
assert.equal(new Set(features.map(f => f.id)).size, 46)
for (const [i, size] of [16, 23, 7].entries()) {
  const expected = features.filter(f => f.priority === 'P' + i).map(f => f.id).sort()
  assert.equal(expected.length, size)
  assert.deepEqual(ids(spec.find(s => s.startsWith('| **Phase ' + (i + 1)))).sort(), expected)
  if (i === 0) assert.deepEqual(ids(prd.find(s => s.startsWith('F1.1、'))).sort(), expected)
}
console.log('功能编号与阶段匹配，P0/P1/P2 共 16/23/7 项')

// R3-B1 补充。若将未归零的源时间直接压成 Float32，两个相邻视频帧会重合。
for (const [base, hz] of [[262144, 60], [86400, 240]]) {
  const pts = [1, 2].map(i => Math.fround(base + i / hz))
  assert.equal(pts[0], pts[1])
  console.log(hz + ' Hz，两个时刻转为 Float32 后均为', pts[0], 's')
}

// R3-B4 补充。先核对跨度冲突，再检查三组同日成功完成的有效负荷。
const span = 115 - 100
assert.ok(span >= 15 || span >= 0.2 * 115)
assert.ok(span < Math.max(15, 0.2 * 115))
console.log('100、110、115 kg 的跨度通过 PRD，未通过技术规范')
function estimate(speeds) {
  const loads = [60, 80, 100]
  const mean = xs => xs.reduce((a, b) => a + b, 0) / xs.length
  const x = mean(loads), y = mean(speeds)
  const a = mean(loads.map((l, i) => (l - x) * (speeds[i] - y))) / mean(loads.map(l => (l - x) ** 2))
  const b = y - a * x
  const r2 = 1 - mean(loads.map((l, i) => (speeds[i] - a * l - b) ** 2)) / mean(speeds.map(v => (v - y) ** 2))
  const maxLoad = Math.max(...loads)
  assert.ok(speeds.every((v, i) => i === 0 || speeds[i - 1] > v + 0.02))
  assert.ok(new Set(loads).size >= 3 && maxLoad - Math.min(...loads) >= Math.max(15, 0.2 * maxLoad))
  assert.ok(r2 >= 0.8 && a >= -0.025 && a <= -0.002)
  const raw = (0.25 - b) / a
  return { a, b, r2, raw, result: Math.min(raw, 1.6 * maxLoad) }
}
const low = estimate([0.32, 0.26, 0.20]), high = estimate([0.90, 0.84, 0.78])
near(low.result, 250 / 3)
near(high.raw, 830 / 3)
near(high.result, 160)
for (const profile of [low, high]) {
  console.log('e1RM 斜率', profile.a.toFixed(3), 'R²', profile.r2, '估算与输出（kg）',
    profile.raw.toFixed(2), profile.result.toFixed(2))
}

// R4-B1。理想针孔投影，片面和轴头均垂直光轴，两者做完全相同的竖直平移。
const f = 1280, diameter = 0.45, plateZ = 3, tipZ = 2.8, speed = 0.9
const scale = diameter / (f * diameter / plateZ)
const measured = z => scale * (f * speed / z)
near(measured(plateZ), speed)
near(measured(tipZ), 0.9642857143)
console.log('片面与轴头测得速度（m/s）', measured(plateZ).toFixed(3), measured(tipZ).toFixed(3))

// R4-B2。只测推进段判定，把解析波形当作滤波后的信号。phase 为一帧内的采样偏移。
function propulsion(hz, phase = 0, useDifference = false) {
  const position = t => 2 / PI * (t - sin(5 * PI * t) / (5 * PI))
  const sampleTime = i => (i + phase) / hz
  const acceleration = useDifference
    ? t => (position(t + 1 / hz) - 2 * position(t) + position(t - 1 / hz)) * hz ** 2
    : t => 10 * sin(5 * PI * t)
  const below = []
  const lastTime = useDifference ? 0.4 - 1 / hz : 0.4
  for (let i = 0; sampleTime(i) <= lastTime; i++) {
    const t = sampleTime(i)
    if (t > 0.2 && acceleration(t) < -g) below.push(i)
  }
  const first = below.find((n, j) => below[j + 1] === n + 1)
  let end = 0.4
  if (first !== undefined) {
    const left = sampleTime(first - 1), right = sampleTime(first)
    end = left + (right - left) * (-g - acceleration(left)) / (acceleration(right) - acceleration(left))
  }
  return { hz, below, end, mpv: position(end) / end }
}
const slow = propulsion(60), fast = propulsion(120)
assert.deepEqual(slow.below, [18])
assert.deepEqual(fast.below, [35, 36, 37])
near(slow.mpv, 0.6366197724)
near(fast.mpv, 0.7748410388)
console.log('推进段终点（s）和 MPV（m/s）', slow, fast)
for (const useDifference of [false, true]) {
  const counts = [60, 120].map(hz => {
    const cases = Array.from({ length: 100 }, (_, i) => propulsion(hz, i / 100, useDifference))
    return cases.filter(test => test.end === 0.4).length
  })
  assert.deepEqual(counts, useDifference ? [73, 0] : [49, 0])
  console.log(useDifference ? '位移中心二阶差分' : '解析加速度', '100 个采样起点中回退到 MCV 的次数（60/120 Hz）', counts)
}

// R4-B3。仅检查规范中的两个阈值区间。
const confidence = 0.40, missingS = 0.8
assert.ok(confidence < 0.5 && !(missingS > 0.5 && confidence < 0.35))
const vx = 0.01, vy = 0
assert.ok(abs(vx) > abs(vy) && Math.hypot(vx, vy) < 0.04)
console.log('0.40 置信度进入预测但未触发低置信告警，0.01 m/s 横移同时满足走步与准静止判据')

// R4-I1。完整 8 格正方形印在圆牌内，检测边占 6 格。另测静置四点单应性的外推。
const detectMm = 100 / Math.SQRT2 * 6 / 8
near(detectMm * f / 3000, 22.627416998)
console.log('100 mm 圆牌最大检测边（mm），在 3 m 处的投影（px）', detectMm, detectMm * f / 3000)
const r = 15, e = 0.1, k = e / (r * r)
const map = (x, y) => [x / (1 + k * y), (y + e) / (1 + k * y)]
for (const i of [-1, 1]) for (const j of [-1, 1]) {
  const [x, y] = map(i * (r + j * e), j * r)
  near(x, i * r)
  near(y, j * r)
}
const travel = (map(0, 0)[1] - map(0, -300)[1]) * 0.08 / (2 * r)
near(travel, 0.9230358974)
console.log('静置角点均值存在 0.1 px 系统偏差时，0.8 m 上行的估计行程（m）', travel)

// R4-I2。组内第 2 次速度损失，比较实时前缀最大值和整组最终最大值。
const vl = (best, current) => 100 * (1 - current / best)
near(vl(0.50, 0.45), 10)
near(vl(0.60, 0.45), 25)
console.log('第 2 次 VL（%），按当时或最终最佳值', vl(0.50, 0.45).toFixed(1), vl(0.60, 0.45).toFixed(1))

// R4-I3。跳深事件顺序为首次触地、离地、再次落地。
const jump = t => g * t * t / 8
const rsi = (td, to, ld) => jump((ld - to) / 240) / ((to - td) / 240)
const flight = 0.5, dz = -0.05, takeoff = g * flight / 2 + dz / flight
const actualHeight = takeoff ** 2 / (2 * g)
near(rsi(100, 136, 256), 2.0430520833)
near(rsi(100, 137, 256), 1.9548419292)
near(100 * (jump(flight) - actualHeight), 2.4490141894)
console.log('RSI（m/s）', rsi(100, 136, 256), rsi(100, 137, 256))
console.log('滞空法高度与给定落地高度差时的质心上升高度（cm）', 100 * jump(flight), 100 * actualHeight)

// P1。按规范 219–220 行复写解析式，与平均力模型的独立黄金分割搜索比较。
function analyticSlope(p, d) {
  const x = Math.cbrt(
    -(g ** 6) * d ** 6 - 18 * g ** 3 * d ** 5 * p ** 2 - 54 * d ** 4 * p ** 4
    + 6 * sqrt(3) * sqrt(2 * g ** 3 * d ** 9 * p ** 6 + 27 * d ** 8 * p ** 8)
  )
  return -(g ** 2) / (3 * p) + (g ** 4 * d ** 4 + 12 * g * d ** 3 * p ** 2) / (3 * d ** 2 * p * x)
    + x / (3 * d ** 2 * p)
}
function numericalSlope(p, d) {
  const height = q => {
    const surplus = 2 * sqrt(p * q) - g
    const v = 2 * surplus / (q + sqrt(q * q + 8 * surplus / d))
    return 2 * v * v / g
  }
  let lo = g * g / (4 * p), hi = 200
  const ratio = (sqrt(5) - 1) / 2
  for (let i = 0; i < 100; i++) {
    const a = hi - ratio * (hi - lo), b = lo + ratio * (hi - lo)
    if (height(a) < height(b)) lo = a
    else hi = b
  }
  assert.ok(lo > g * g / (4 * p) && hi < 200)
  return -(lo + hi) / 2
}
let maxDifference = 0
for (let i = 0; i <= 12; i++) for (let j = 0; j <= 12; j++) {
  const p = 10 + 2.5 * i, d = 0.25 + 0.025 * j
  maxDifference = Math.max(maxDifference, abs(analyticSlope(p, d) - numericalSlope(p, d)))
}
assert.ok(maxDifference < 0.01)
console.log('Samozino 13×13 网格最大斜率差（1/s）', maxDifference)

// P2。固定起跑偏移为零，改变时间常数，同一分段成绩可对应不同的最大速度。
const vmax = tau => 10 / (2 + tau * Math.exp(-2 / tau) - tau)
near(vmax(0.5), 6.6262122299)
near(vmax(1), 8.8079707798)
console.log('10 m 用时 2 s 的两个相容渐近速度（m/s）', vmax(0.5), vmax(1))
