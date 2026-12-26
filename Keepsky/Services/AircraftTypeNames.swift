import Foundation

// Aircraft types in words from their ICAO type designators ("B789" → "Boeing 787-9"), for the plane details in the sky
// view. A plain table of common airliners, regional jets, business jets and light aircraft; manufacturer and model
// names are proper names, so they aren't translated. Pure, for tests.

enum AircraftTypeNames {
    static let table: [String: String] = [
        // Airbus
        "A19N": "Airbus A319neo", "A20N": "Airbus A320neo", "A21N": "Airbus A321neo",
        "A318": "Airbus A318", "A319": "Airbus A319", "A320": "Airbus A320", "A321": "Airbus A321",
        "A332": "Airbus A330-200", "A333": "Airbus A330-300", "A337": "Airbus A330 Beluga XL",
        "A338": "Airbus A330-800", "A339": "Airbus A330-900",
        "A342": "Airbus A340-200", "A343": "Airbus A340-300", "A345": "Airbus A340-500", "A346": "Airbus A340-600",
        "A359": "Airbus A350-900", "A35K": "Airbus A350-1000",
        "A388": "Airbus A380-800",
        "BCS1": "Airbus A220-100", "BCS3": "Airbus A220-300",
        "A306": "Airbus A300-600", "A310": "Airbus A310", "A400": "Airbus A400M",
        // Boeing
        "B712": "Boeing 717",
        "B731": "Boeing 737-100", "B732": "Boeing 737-200", "B733": "Boeing 737-300", "B734": "Boeing 737-400",
        "B735": "Boeing 737-500", "B736": "Boeing 737-600", "B737": "Boeing 737-700", "B738": "Boeing 737-800",
        "B739": "Boeing 737-900",
        "B37M": "Boeing 737 MAX 7", "B38M": "Boeing 737 MAX 8", "B39M": "Boeing 737 MAX 9", "B3XM": "Boeing 737 MAX 10",
        "B742": "Boeing 747-200", "B744": "Boeing 747-400", "B748": "Boeing 747-8", "B74S": "Boeing 747SP",
        "B752": "Boeing 757-200", "B753": "Boeing 757-300",
        "B762": "Boeing 767-200", "B763": "Boeing 767-300", "B764": "Boeing 767-400",
        "B772": "Boeing 777-200", "B77L": "Boeing 777-200LR", "B773": "Boeing 777-300", "B77W": "Boeing 777-300ER",
        "B778": "Boeing 777-8", "B779": "Boeing 777-9",
        "B788": "Boeing 787-8", "B789": "Boeing 787-9", "B78X": "Boeing 787-10",
        "MD11": "McDonnell Douglas MD-11", "MD82": "McDonnell Douglas MD-82", "MD83": "McDonnell Douglas MD-83",
        "MD88": "McDonnell Douglas MD-88", "MD90": "McDonnell Douglas MD-90", "DC10": "McDonnell Douglas DC-10",
        // Embraer
        "E135": "Embraer ERJ 135", "E145": "Embraer ERJ 145", "E170": "Embraer 170", "E75L": "Embraer 175",
        "E75S": "Embraer 175", "E190": "Embraer 190", "E195": "Embraer 195", "E290": "Embraer 190-E2",
        "E295": "Embraer 195-E2", "E275": "Embraer 175-E2",
        "E50P": "Embraer Phenom 100", "E55P": "Embraer Phenom 300", "E545": "Embraer Praetor 500",
        "E550": "Embraer Praetor 600",
        // Bombardier and Mitsubishi regional jets
        "CRJ1": "Bombardier CRJ100", "CRJ2": "Bombardier CRJ200", "CRJ7": "Bombardier CRJ700",
        "CRJ9": "Bombardier CRJ900", "CRJX": "Bombardier CRJ1000",
        // Turboprops
        "AT43": "ATR 42-300", "AT45": "ATR 42-500", "AT46": "ATR 42-600", "AT72": "ATR 72", "AT75": "ATR 72-500",
        "AT76": "ATR 72-600",
        "DH8A": "De Havilland Dash 8-100", "DH8B": "De Havilland Dash 8-200", "DH8C": "De Havilland Dash 8-300",
        "DH8D": "De Havilland Dash 8-400",
        "SF34": "Saab 340", "B190": "Beechcraft 1900", "JS41": "BAe Jetstream 41", "D328": "Dornier 328",
        "PC12": "Pilatus PC-12", "C208": "Cessna 208 Caravan", "DHC6": "De Havilland Twin Otter",
        "BE20": "Beechcraft King Air 200", "B350": "Beechcraft King Air 350", "BE9L": "Beechcraft King Air 90",
        "TBM7": "Daher TBM 700", "TBM8": "Daher TBM 850", "TBM9": "Daher TBM 900",
        // Other airliners
        "C919": "COMAC C919", "AJ27": "COMAC ARJ21", "SU95": "Sukhoi Superjet 100", "B462": "BAe 146-200",
        "RJ85": "Avro RJ85", "RJ1H": "Avro RJ100", "F100": "Fokker 100", "F70": "Fokker 70",
        // Business jets
        "GLF4": "Gulfstream IV", "GLF5": "Gulfstream V", "GLF6": "Gulfstream G650", "GA5C": "Gulfstream G500",
        "GA6C": "Gulfstream G600", "G280": "Gulfstream G280", "GLEX": "Bombardier Global Express",
        "GL5T": "Bombardier Global 5000", "GL7T": "Bombardier Global 7500",
        "CL30": "Bombardier Challenger 300", "CL35": "Bombardier Challenger 350", "CL60": "Bombardier Challenger 600",
        "LJ45": "Learjet 45", "LJ60": "Learjet 60", "LJ75": "Learjet 75",
        "C25A": "Cessna Citation CJ2", "C25B": "Cessna Citation CJ3", "C25C": "Cessna Citation CJ4",
        "C510": "Cessna Citation Mustang", "C525": "Cessna CitationJet", "C560": "Cessna Citation V",
        "C56X": "Cessna Citation Excel", "C680": "Cessna Citation Sovereign", "C68A": "Cessna Citation Latitude",
        "C700": "Cessna Citation Longitude", "C750": "Cessna Citation X",
        "F2TH": "Dassault Falcon 2000", "F900": "Dassault Falcon 900", "FA7X": "Dassault Falcon 7X",
        "FA8X": "Dassault Falcon 8X", "FA50": "Dassault Falcon 50",
        "PC24": "Pilatus PC-24", "HDJT": "Honda HondaJet", "SF50": "Cirrus Vision Jet",
        // Light aircraft
        "C150": "Cessna 150", "C152": "Cessna 152", "C162": "Cessna 162 Skycatcher", "C172": "Cessna 172 Skyhawk",
        "C182": "Cessna 182 Skylane", "C206": "Cessna 206", "C210": "Cessna 210", "C310": "Cessna 310",
        "P28A": "Piper Cherokee", "P28R": "Piper Arrow", "P32R": "Piper Lance", "PA31": "Piper Navajo",
        "PA34": "Piper Seneca", "PA44": "Piper Seminole", "PA46": "Piper Malibu",
        "SR20": "Cirrus SR20", "SR22": "Cirrus SR22", "S22T": "Cirrus SR22T", "DA40": "Diamond DA40",
        "DA42": "Diamond DA42", "DA62": "Diamond DA62", "BE36": "Beechcraft Bonanza", "BE58": "Beechcraft Baron",
        "M20P": "Mooney M20",
        // Helicopters
        "EC35": "Airbus H135", "EC45": "Airbus H145", "EC30": "Airbus H130", "AS50": "Airbus AS350",
        "A109": "Leonardo AW109", "A139": "Leonardo AW139", "B06": "Bell 206", "B407": "Bell 407",
        "B429": "Bell 429", "S76": "Sikorsky S-76", "R44": "Robinson R44", "R22": "Robinson R22", "R66": "Robinson R66",
        // Military transports often seen overhead
        "C130": "Lockheed C-130 Hercules", "C30J": "Lockheed C-130J Super Hercules", "C17": "Boeing C-17 Globemaster III",
        "K35R": "Boeing KC-135 Stratotanker", "P8": "Boeing P-8 Poseidon",
    ]

    /// The type in words, e.g. "Boeing 787-9" for "B789"; nil for a designator the table doesn't know.
    static func name(for code: String?) -> String? {
        guard let c = code?.trimmingCharacters(in: .whitespaces).uppercased(), !c.isEmpty else { return nil }
        return table[c]
    }
}
