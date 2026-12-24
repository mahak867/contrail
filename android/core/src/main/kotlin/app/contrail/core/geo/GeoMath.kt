package app.contrail.core.geo

import app.contrail.core.model.Coord
import app.contrail.core.model.Flight
import kotlin.math.PI
import kotlin.math.asin
import kotlin.math.atan2
import kotlin.math.cos
import kotlin.math.min
import kotlin.math.roundToInt
import kotlin.math.sin
import kotlin.math.sqrt

/** Distances and directions on a round earth. */
object GeoMath {
    const val EARTH_RADIUS_KM = 6371.0088
    const val EARTH_CIRCUMFERENCE_KM = 40_075.017

    fun rad(degrees: Double): Double = degrees * PI / 180
    fun deg(radians: Double): Double = radians * 180 / PI

    fun distanceKm(a: Coord, b: Coord): Double {
        val dLat = rad(b.lat - a.lat)
        val dLon = rad(b.lon - a.lon)
        val h = sin(dLat / 2) * sin(dLat / 2) + cos(rad(a.lat)) * cos(rad(b.lat)) * sin(dLon / 2) * sin(dLon / 2)
        return 2 * EARTH_RADIUS_KM * asin(min(1.0, sqrt(h)))
    }

    /** Direction to set off in from [a] to reach [b], degrees clockwise from north. */
    fun bearing(a: Coord, b: Coord): Double {
        val lat1 = rad(a.lat)
        val lat2 = rad(b.lat)
        val dLon = rad(b.lon - a.lon)
        val y = sin(dLon) * cos(lat2)
        val x = cos(lat1) * sin(lat2) - sin(lat1) * cos(lat2) * cos(dLon)
        return (deg(atan2(y, x)) + 360) % 360
    }

    /** The point a [fraction] of the way along the great circle from [a] to [b]. */
    fun interpolate(a: Coord, b: Coord, fraction: Double): Coord {
        val d = distanceKm(a, b) / EARTH_RADIUS_KM
        if (d < 1e-9) return a
        val lat1 = rad(a.lat)
        val lon1 = rad(a.lon)
        val lat2 = rad(b.lat)
        val lon2 = rad(b.lon)
        val p = sin((1 - fraction) * d) / sin(d)
        val q = sin(fraction * d) / sin(d)
        val x = p * cos(lat1) * cos(lon1) + q * cos(lat2) * cos(lon2)
        val y = p * cos(lat1) * sin(lon1) + q * cos(lat2) * sin(lon2)
        val z = p * sin(lat1) + q * sin(lat2)
        return Coord(deg(atan2(z, sqrt(x * x + y * y))), deg(atan2(y, x)))
    }

    /** Where you are after [distanceKm] from [a] along the great circle that starts at [bearingDeg]. */
    fun destination(a: Coord, bearingDeg: Double, distanceKm: Double): Coord {
        val d = distanceKm / EARTH_RADIUS_KM
        val course = rad(bearingDeg)
        val lat1 = rad(a.lat)
        val lat2 = asin(sin(lat1) * cos(d) + cos(lat1) * sin(d) * cos(course))
        val lon2 = rad(a.lon) + atan2(sin(course) * sin(d) * cos(lat1), cos(d) - sin(lat1) * sin(lat2))
        return Coord(deg(lat2), wrapLon(deg(lon2)))
    }

    fun greatCircle(a: Coord, b: Coord, segments: Int = 96): List<Coord> =
        (0..segments).map { interpolate(a, b, it.toDouble() / segments) }

    /** Usual gate-to-gate time for a distance, for flights whose arrival nobody gave. */
    fun typicalBlockMinutes(distanceKm: Double): Int = (distanceKm / 820 * 60 + 32).roundToInt()

    internal fun wrapLon(lon: Double): Double = (lon + 540).mod(360.0) - 180
}

val Flight.distanceKm: Double get() = GeoMath.distanceKm(departure.airport.coord, arrival.airport.coord)
