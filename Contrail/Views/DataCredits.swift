import SwiftUI

/// Credit links for the data sources whose terms ask for a visible mention, with a link, wherever their data is
/// shown: Open-Meteo (CC BY 4.0), OpenStreetMap (ODbL) and AeroDataBox (free plans). Small and quiet on purpose.
/// docs/DATA-SOURCES.md lists every source and where it is credited.
enum DataCredits {
    static let openMeteo: URL = URL(string: "https://open-meteo.com/")!
    static let openStreetMap: URL = URL(string: "https://www.openstreetmap.org/copyright")!
    static let aeroDataBox: URL = URL(string: "https://aerodatabox.com")!
    static let ourAirports: URL = URL(string: "https://ourairports.com/data/")!

    /// True when any of the flight's values came from AeroDataBox (a live flight, or a stamp naming it).
    static func showsAeroDataBox(_ flight: Flight) -> Bool {
        if flight.source == .live { return true }
        guard let stamps = flight.stamps else { return false }
        return stamps.values.contains { $0.source == DelayLogic.adbSource }
    }
}

/// One credit line: an underlined link in caption2, in the muted colour, so it reads as a footnote and not as an
/// action.
struct DataCreditLink: View {
    var text: String
    var url: URL

    var body: some View {
        Link(destination: url) {
            Text(text)
                .underline()
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
        }
        .font(.caption2)
        .foregroundStyle(Theme.muted)
        .padding(.vertical, 2)
        .contentShape(Rectangle())
    }
}

/// "Weather data by Open-Meteo.com", next to every forecast from Open-Meteo.
struct OpenMeteoCredit: View {
    var body: some View {
        DataCreditLink(text: String(localized: "Weather data by Open-Meteo.com"), url: DataCredits.openMeteo)
    }
}

/// "© OpenStreetMap contributors", next to gate positions and other map data from OpenStreetMap.
struct OpenStreetMapCredit: View {
    var body: some View {
        DataCreditLink(text: String(localized: "© OpenStreetMap contributors"), url: DataCredits.openStreetMap)
    }
}

/// "Data by AeroDataBox", next to schedules, status, gates, aircraft and airport delays from AeroDataBox.
struct AeroDataBoxCredit: View {
    var body: some View {
        DataCreditLink(text: String(localized: "Data by AeroDataBox"), url: DataCredits.aeroDataBox)
    }
}

/// The data sources and their licences, as rows of the About section in Settings.
struct AboutCredits: View {
    var body: some View {
        Group {
            Text(String(localized: "Flight schedules, status, gates and aircraft: AeroDataBox via RapidAPI, with your own key. Aircraft photos belong to their photographers and are credited under each photo."))
                .font(.footnote)
            Text(String(localized: "Live positions: adsb.fi open data first, then adsb.lol when you switch it on, then the OpenSky Network. adsb.fi and adsb.lol are volunteer networks of ADS-B receivers. Routes and aircraft for planes near you: adsbdb and hexdb.io."))
                .font(.footnote)
            Text(String(localized: "Air traffic programs: FAA National Airspace System Status. NOTAMs: FAA NOTAM API, with your own free keys. Aviation weather: NOAA Aviation Weather Center."))
                .font(.footnote)
            Text(String(localized: "Arrival forecasts: Open-Meteo, under CC BY 4.0. Public holidays: Nager.Date."))
                .font(.footnote)
            Text(String(localized: "Airports: OurAirports (public domain), with time zones and city names from OpenFlights under the Open Database License (ODbL). Airport guide places, gates and terminals © OpenStreetMap contributors, under the ODbL."))
                .font(.footnote)
            Text(String(localized: "Maps by Apple. Web pages for shared flights draw land from Natural Earth (public domain)."))
                .font(.footnote)
        }
        Group {
            Link("adsb.fi", destination: ADSBNetwork.adsbFi.homepage)
                .font(.footnote)
            AboutCreditLink(name: "OpenSky Network", url: ADSBNetwork.openSky.homepage)
            AboutCreditLink(name: "AeroDataBox", url: DataCredits.aeroDataBox)
            AboutCreditLink(name: "Open-Meteo", url: DataCredits.openMeteo)
            AboutCreditLink(name: "OpenStreetMap", url: DataCredits.openStreetMap)
            AboutCreditLink(name: "OurAirports", url: DataCredits.ourAirports)
        }
    }
}

/// A source's name as a link. Proper names, not translated.
private struct AboutCreditLink: View {
    var name: String
    var url: URL

    var body: some View {
        Link(destination: url) {
            Text(verbatim: name)
        }
        .font(.footnote)
    }
}
