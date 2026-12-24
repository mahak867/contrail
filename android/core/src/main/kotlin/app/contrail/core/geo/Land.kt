package app.contrail.core.geo

import app.contrail.core.model.Coord
import kotlin.math.acos
import kotlin.math.cos
import kotlin.math.sin
import kotlin.math.sqrt

/**
 * The world's coastlines, for the globe the app draws itself: no map service, key or network needed, and nobody else
 * learns which flight is being followed.
 */
class Land(val rings: List<Ring>) {
    /** One coastline. Points are kept as unit vectors (x, y, z in turn), which is what drawing a globe needs. */
    class Ring(lonLat: FloatArray) {
        val lonLat: FloatArray = lonLat
        val size: Int = lonLat.size / 2
        val xyz = FloatArray(size * 3)
        /** A cone from the globe's middle that holds the whole ring, to skip it when it can't be on screen. */
        val center = FloatArray(3)
        val reach: Float

        init {
            var sx = 0.0; var sy = 0.0; var sz = 0.0
            for (i in 0 until size) {
                unit(lonLat[i * 2 + 1].toDouble(), lonLat[i * 2].toDouble(), xyz, i * 3)
                sx += xyz[i * 3]; sy += xyz[i * 3 + 1]; sz += xyz[i * 3 + 2]
            }
            val length = sqrt(sx * sx + sy * sy + sz * sz).coerceAtLeast(1e-9)
            center[0] = (sx / length).toFloat(); center[1] = (sy / length).toFloat(); center[2] = (sz / length).toFloat()
            var least = 1f
            for (i in 0 until size) {
                least = minOf(least, xyz[i * 3] * center[0] + xyz[i * 3 + 1] * center[1] + xyz[i * 3 + 2] * center[2])
            }
            reach = acos(least.coerceIn(-1f, 1f))
        }

        fun contains(place: Coord): Boolean {
            var inside = false
            var j = size - 1
            for (i in 0 until size) {
                val xi = lonLat[i * 2]; val yi = lonLat[i * 2 + 1]
                val xj = lonLat[j * 2]; val yj = lonLat[j * 2 + 1]
                if ((yi > place.lat) != (yj > place.lat) && place.lon < (xj - xi) * (place.lat - yi) / (yj - yi) + xi) inside = !inside
                j = i
            }
            return inside
        }
    }

    companion object {
        private const val UNIT = 0.05f

        fun parse(text: String): Land = Land(
            text.lineSequence().filter { it.isNotBlank() && !it.startsWith("#") }.map { line ->
                val steps = line.split(' ')
                val out = FloatArray(steps.size)
                var x = 0; var y = 0
                for (i in 0 until steps.size / 2) {
                    x += steps[i * 2].toInt(); y += steps[i * 2 + 1].toInt()
                    out[i * 2] = x * UNIT; out[i * 2 + 1] = y * UNIT
                }
                Ring(out)
            }.toList(),
        )

        val world: Land by lazy {
            parse(checkNotNull(Land::class.java.getResourceAsStream("/land.txt")) { "land.txt is missing" }.bufferedReader().use { it.readText() })
        }

        fun unit(lat: Double, lon: Double, into: FloatArray, at: Int) {
            val la = GeoMath.rad(lat); val lo = GeoMath.rad(lon)
            into[at] = (cos(la) * cos(lo)).toFloat()
            into[at + 1] = (cos(la) * sin(lo)).toFloat()
            into[at + 2] = sin(la).toFloat()
        }
    }
}
