package sport.kernel

import kotlin.math.abs
import kotlin.math.min

data class Vector2(val x: Double, val y: Double)

/** 等比完整显示（可能有黑边）时，视图坐标与画面像素的互换。 */
class AspectFitMapping private constructor(val scale: Double, val offset: Vector2) {
    fun toView(p: Vector2) = Vector2(p.x * scale + offset.x, p.y * scale + offset.y)
    fun toContent(p: Vector2) = Vector2((p.x - offset.x) / scale, (p.y - offset.y) / scale)
    fun toView(length: Double) = length * scale
    fun toContent(length: Double) = length / scale

    companion object {
        /** 任一边不是正数时返回 null。 */
        fun of(content: Vector2, container: Vector2): AspectFitMapping? {
            if (content.x <= 0 || content.y <= 0 || container.x <= 0 || container.y <= 0) return null
            val scale = min(container.x / content.x, container.y / content.y)
            return AspectFitMapping(scale, Vector2((container.x - content.x * scale) / 2, (container.y - content.y * scale) / 2))
        }
    }
}

/** 编码画面到显示画面的顺时针旋转。安卓相机交付的画面是传感器方向，竖持时通常要转 90°。 */
enum class QuarterTurn(val degrees: Int) {
    NONE(0), RIGHT(90), HALF(180), LEFT(270);

    /** 编码尺寸为 size 时的显示尺寸。 */
    fun displaySize(encoded: Vector2) = if (this == RIGHT || this == LEFT) Vector2(encoded.y, encoded.x) else encoded

    fun toDisplay(p: Vector2, encoded: Vector2) = when (this) {
        NONE -> p
        RIGHT -> Vector2(encoded.y - p.y, p.x)
        HALF -> Vector2(encoded.x - p.x, encoded.y - p.y)
        LEFT -> Vector2(p.y, encoded.x - p.x)
    }

    fun toEncoded(q: Vector2, encoded: Vector2) = when (this) {
        NONE -> q
        RIGHT -> Vector2(q.y, encoded.y - q.x)
        HALF -> Vector2(encoded.x - q.x, encoded.y - q.y)
        LEFT -> Vector2(encoded.x - q.y, q.x)
    }

    /** 显示画面里的方向换到编码画面。 */
    fun directionToEncoded(d: Vector2): Vector2 {
        val zero = Vector2(0.0, 0.0)
        val o = toEncoded(zero, zero)
        val p = toEncoded(d, zero)
        return Vector2(p.x - o.x, p.y - o.y)
    }

    companion object {
        fun ofDegrees(degrees: Int): QuarterTurn? = entries.firstOrNull { it.degrees == ((degrees % 360) + 360) % 360 }

        /** 由方向矩阵的线性部分识别。含镜像或任意角度时返回 null。 */
        fun ofMatrix(a: Double, b: Double, c: Double, d: Double): QuarterTurn? {
            fun near(x: Double, y: Double) = abs(x - y) < 1e-3
            return when {
                near(a, 1.0) && near(b, 0.0) && near(c, 0.0) && near(d, 1.0) -> NONE
                near(a, 0.0) && near(b, 1.0) && near(c, -1.0) && near(d, 0.0) -> RIGHT
                near(a, -1.0) && near(b, 0.0) && near(c, 0.0) && near(d, -1.0) -> HALF
                near(a, 0.0) && near(b, -1.0) && near(c, 1.0) && near(d, 0.0) -> LEFT
                else -> null
            }
        }
    }
}
