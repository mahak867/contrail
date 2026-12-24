package app.contrail.core.geo

import app.contrail.core.model.Coord
import java.time.Instant
import kotlin.math.asin
import kotlin.math.atan2
import kotlin.math.cos
import kotlin.math.sin

/** Where the sun stands, good to a fraction of a degree: enough to shade the night side of a map. */
object SunMath {
    /** The place where the sun is straight overhead at [at]. */
    fun subsolarPoint(at: Instant): Coord {
        val n = at.toEpochMilli() / 86_400_000.0 + 2_440_587.5 - 2_451_545.0
        val meanLongitude = (280.46 + 0.9856474 * n) % 360
        val anomaly = GeoMath.rad((357.528 + 0.9856003 * n) % 360)
        val lambda = GeoMath.rad(meanLongitude + 1.915 * sin(anomaly) + 0.020 * sin(2 * anomaly))
        val tilt = GeoMath.rad(23.439 - 0.0000004 * n)
        val declination = asin(sin(tilt) * sin(lambda))
        val ascension = atan2(cos(tilt) * sin(lambda), cos(lambda))
        val siderealDeg = (280.46061837 + 360.98564736629 * n) % 360
        return Coord(GeoMath.deg(declination), GeoMath.wrapLon(GeoMath.deg(ascension) - siderealDeg))
    }

    /** Degrees above the horizon at [place]; negative after sunset. */
    fun elevation(place: Coord, at: Instant): Double =
        90 - GeoMath.deg(GeoMath.distanceKm(place, subsolarPoint(at)) / GeoMath.EARTH_RADIUS_KM)
}
