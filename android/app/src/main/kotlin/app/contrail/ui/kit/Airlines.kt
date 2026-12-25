package app.contrail.ui.kit

import app.contrail.core.flight.FlightNumber
import app.contrail.core.model.Flight

/** The names of the airlines people type most, by the two or three letter code in front of a flight number. */
object Airlines {
    private val names: Map<String, String> by lazy {
        buildMap {
            for (line in table.trimIndent().lines()) {
                val (iata, icao, name) = line.split(' ', limit = 3)
                put(iata, name)
                if (icao != "-") put(icao, name)
            }
        }
    }

    /** Null for a code that isn't in the list, unless one of [yours] already flew under it. */
    fun name(flightNumber: String, yours: List<Flight> = emptyList()): String? {
        val code = FlightNumber.parse(flightNumber)?.airline ?: return null
        return names[code] ?: yours.firstOrNull { it.airlineIata == code && it.airlineName.isNotBlank() }?.airlineName
    }

    private const val table = """
        3L ADY Air Arabia Abu Dhabi
        3U CSC Sichuan Airlines
        4Y OCN Discover Airlines
        5J CEB Cebu Pacific
        6E IGO IndiGo
        9I LLR Alliance Air
        A3 AEE Aegean Airlines
        AA AAL American Airlines
        AC ACA Air Canada
        AD AZU Azul Brazilian Airlines
        AF AFR Air France
        AH DAH Air Algérie
        AI AIC Air India
        AK AXM AirAsia
        AM AMX Aeroméxico
        AR ARG Aerolíneas Argentinas
        AS ASA Alaska Airlines
        AT RAM Royal Air Maroc
        AV AVA Avianca
        AY FIN Finnair
        AZ ITY ITA Airways
        B2 BRU Belavia
        B6 JBU JetBlue
        BA BAW British Airways
        BF FBU French Bee
        BG BBC Biman Bangladesh Airlines
        BI RBA Royal Brunei Airlines
        BR EVA EVA Air
        BT BTI airBaltic
        BW BWA Caribbean Airlines
        BY TOM TUI Airways
        CA CCA Air China
        CI CAL China Airlines
        CM CMP Copa Airlines
        CU CUB Cubana
        CX CPA Cathay Pacific
        CZ CSN China Southern Airlines
        D7 XAX AirAsia X
        DE CFG Condor
        DL DAL Delta Air Lines
        DT DTA TAAG Angola Airlines
        DY NOZ Norwegian
        EI EIN Aer Lingus
        EK UAE Emirates
        EN DLA Air Dolomiti
        ET ETH Ethiopian Airlines
        EW EWG Eurowings
        EY ETD Etihad Airways
        F3 FAD flyadeal
        F9 FFT Frontier Airlines
        FA SFR FlySafair
        FD AIQ Thai AirAsia
        FI ICE Icelandair
        FJ FJI Fiji Airways
        FR RYR Ryanair
        FZ FDB flydubai
        G3 GLO GOL Linhas Aéreas
        G4 AAY Allegiant Air
        G9 ABY Air Arabia
        GA GIA Garuda Indonesia
        GF GFA Gulf Air
        H2 SKU Sky Airline
        HA HAL Hawaiian Airlines
        HU CHH Hainan Airlines
        HV TRA Transavia
        HY UZB Uzbekistan Airways
        IA IAW Iraqi Airways
        IB IBE Iberia
        IC - Fly91
        ID BTK Batik Air
        IR IRA Iran Air
        IX AXB Air India Express
        J2 AHY Azerbaijan Airlines
        J9 JZR Jazeera Airways
        JA JAT JetSMART
        JL JAL Japan Airlines
        JQ JST Jetstar Airways
        JT LNI Lion Air
        JU ASL Air Serbia
        K6 KHV Cambodia Angkor Air
        KC KZR Air Astana
        KE KAL Korean Air
        KL KLM KLM
        KM KMM KM Malta Airlines
        KQ KQA Kenya Airways
        KU KAC Kuwait Airways
        LA LAN LATAM Airlines
        LG LGL Luxair
        LH DLH Lufthansa
        LM LOG Loganair
        LO LOT LOT Polish Airlines
        LS EXS Jet2
        LX SWR Swiss
        LY ELY El Al
        ME MEA Middle East Airlines
        MH MAS Malaysia Airlines
        MK MAU Air Mauritius
        MM APJ Peach Aviation
        MS MSR EgyptAir
        MU CES China Eastern Airlines
        MX MNX Breeze Airways
        NH ANA All Nippon Airways
        NK NKS Spirit Airlines
        NZ ANZ Air New Zealand
        OD MXD Batik Air Malaysia
        OG PTR Play
        OM MGL MIAT Mongolian Airlines
        OS AUA Austrian Airlines
        OU CTN Croatia Airlines
        OV OMS SalamAir
        OZ AAR Asiana Airlines
        P4 APK Air Peace
        PC PGT Pegasus Airlines
        PD POE Porter Airlines
        PG BKP Bangkok Airways
        PK PIA Pakistan International Airlines
        PR PAL Philippine Airlines
        QF QFA Qantas
        QH BAV Bamboo Airways
        QP AKJ Akasa Air
        QR QTR Qatar Airways
        QS TVS Smartwings
        QV LAO Lao Airlines
        QZ AWQ Indonesia AirAsia
        RA RNA Nepal Airlines
        RJ RJA Royal Jordanian
        RO ROT Tarom
        RX RXI Riyadh Air
        S5 SDG Star Air
        S7 SBI S7 Airlines
        SA SAA South African Airways
        SG SEJ SpiceJet
        SK SAS Scandinavian Airlines
        SL TLM Thai Lion Air
        SM SMC Air Cairo
        SN BEL Brussels Airlines
        SQ SIA Singapore Airlines
        SS CRL Corsair
        SU AFL Aeroflot
        SV SVA Saudia
        SY SCX Sun Country Airlines
        TC ATC Air Tanzania
        TG THA Thai Airways
        TK THY Turkish Airlines
        TO TVF Transavia France
        TP TAP TAP Air Portugal
        TR TGW Scoot
        TS TSC Air Transat
        TU TAR Tunisair
        U2 EZY easyJet
        UA UAL United Airlines
        UL ALK SriLankan Airlines
        UO HKE HK Express
        UX AEA Air Europa
        V7 VOE Volotea
        VA VOZ Virgin Australia
        VB VIV Viva Aerobus
        VJ VJC VietJet Air
        VN HVN Vietnam Airlines
        VS VIR Virgin Atlantic
        VY VLG Vueling
        VZ TVJ Thai Vietjet Air
        W5 IRM Mahan Air
        W6 WZZ Wizz Air
        WB RWD RwandAir
        WF WIF Widerøe
        WK EDW Edelweiss Air
        WN SWA Southwest Airlines
        WS WJA WestJet
        WY OMA Oman Air
        XP VXP Avelo Airlines
        XQ SXS SunExpress
        XY KNE flynas
        Y4 VOI Volaris
        """
}
