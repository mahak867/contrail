package app.contrail.core.flight

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.time.ZoneId
import java.util.Locale

class FmtTest {
    private val noon = at("2026-06-01T12:05:00Z")
    private val delhi = DEL.zone

    @Test fun `clock times are the airport's, in 12 or 24 hours`() {
        assertEquals("08:05", Fmt.time(noon, JFK.zone, use24Hour = true, locale = Locale.US))
        assertEquals("8:05 AM", Fmt.time(noon, JFK.zone, use24Hour = false, locale = Locale.US))
        assertEquals("8:05 AM", Fmt.time(noon, JFK.zone, use24Hour = null, locale = Locale.US))
        assertEquals("08:05", Fmt.time(noon, JFK.zone, use24Hour = null, locale = Locale.GERMANY))
        assertEquals("17:35", Fmt.time(noon, delhi, use24Hour = true, locale = Locale("hi", "IN")))
        assertEquals("下午5:35", Fmt.time(noon, delhi, use24Hour = false, locale = Locale.TAIWAN).replace(" ", ""))
        assertTrue(Fmt.uses24Hour(Locale.FRANCE))
        assertFalse(Fmt.uses24Hour(Locale.US))
    }

    @Test fun `every language gets a time and a day`() {
        Locale.getAvailableLocales().forEach {
            for (use24 in listOf(true, false)) assertTrue(it.toString(), Fmt.time(noon, delhi, use24, it).isNotBlank())
            assertTrue(it.toString(), Fmt.day(noon, delhi, it).isNotBlank() && Fmt.dayYear(noon, delhi, it).isNotBlank())
        }
    }

    @Test fun `days are written in the language's own order`() {
        assertEquals("Mon, Jun 1", Fmt.day(noon, JFK.zone, Locale.US))
        assertEquals("Mon 1 Jun", Fmt.day(noon, JFK.zone, Locale.UK))
        assertEquals("Jun 1, 2026", Fmt.dayYear(noon, JFK.zone, Locale.US))
        assertEquals("1 Jun 2026", Fmt.dayYear(noon, JFK.zone, Locale.UK))
        assertEquals("2026年6月1日", Fmt.dayYear(noon, JFK.zone, Locale.JAPAN))
        assertEquals("the date at the airport", "Tue 2 Jun", Fmt.day(at("2026-06-01T20:00:00Z"), delhi, Locale.UK))
    }

    @Test fun `zones use names people know, otherwise the place`() {
        assertEquals("EDT", Fmt.zoneLabel(noon, JFK.zone))
        assertEquals("BST", Fmt.zoneLabel(noon, LHR.zone))
        assertEquals("GMT", Fmt.zoneLabel(at("2026-01-01T00:00:00Z"), LHR.zone))
        assertEquals("GMT", Fmt.zoneLabel(noon, ZoneId.of("Africa/Accra")))
        assertEquals("Delhi time", Fmt.zoneLabel(noon, delhi, "Delhi"))
        assertEquals("Kolkata time", Fmt.zoneLabel(noon, ZoneId.of("Asia/Calcutta")))
        assertEquals("Sao Paulo time", Fmt.zoneLabel(noon, ZoneId.of("America/Sao_Paulo")))
        assertEquals("GMT+05:00", Fmt.zoneLabel(noon, ZoneId.of("+05:00")))
        assertNull(Fmt.zoneCity("Etc/GMT-9"))
    }

    @Test fun `the zone is named only away from home`() {
        assertEquals(Fmt.time(noon, JFK.zone), Fmt.timeNamingZone(noon, JFK.zone, device = ZoneId.of("America/Toronto")))
        assertEquals("${Fmt.time(noon, delhi)} Delhi time", Fmt.timeNamingZone(noon, delhi, "Delhi", device = LHR.zone))
    }

    @Test fun `arriving on another date is marked`() {
        assertEquals("+1", Fmt.dayOffset(at("2026-06-01T22:00:00Z"), LHR.zone, at("2026-06-02T06:00:00Z"), JFK.zone))
        assertNull(Fmt.dayOffset(T0, LHR.zone, T0 + hours(8), JFK.zone))
        assertEquals("-1", Fmt.dayOffset(at("2026-06-01T15:30:00Z"), ZoneId.of("Asia/Tokyo"), at("2026-06-01T23:00:00Z"), ZoneId.of("Pacific/Honolulu")))
    }

    @Test fun `spans of time`() {
        assertEquals("45m", Fmt.duration(min(45)))
        assertEquals("2h 05m", Fmt.duration(min(125)))
        assertEquals("38 min", Fmt.minutes(38))
        assertEquals("2h 30m", Fmt.minutes(150))
        assertEquals("in 2h 05m", Fmt.relative(T0 + min(125), T0))
        assertEquals("5m ago", Fmt.relative(T0 - min(5), T0))
        assertEquals("now", Fmt.relative(T0.plusSeconds(30), T0))
        assertEquals("just now", Fmt.ago(T0.minusSeconds(30), T0))
        assertEquals("4m ago", Fmt.ago(T0 - min(4), T0))
        assertEquals("25m late", Fmt.delay(25))
        assertEquals("10m early", Fmt.delay(-10))
        assertEquals("On time", Fmt.delay(4))
    }

    @Test fun `distances in the reader's unit and number style`() {
        assertEquals("5,540 km", Fmt.distance(5540.4, miles = false, locale = Locale.US))
        assertEquals("3,442 mi", Fmt.distance(5540.0, miles = true, locale = Locale.US))
        assertEquals("5.540 km", Fmt.distance(5540.0, miles = false, locale = Locale.GERMANY))
        assertEquals("12.5", Fmt.number(12.46, 1, Locale.US))
    }
}
