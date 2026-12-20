import Amtrak
import Foundation
import Testing
@testable import TrainTime

/// What the API sends for Ames, Iowa: a single space where the name goes.
private let amesJSON = """
{"name":" ","code":"AMI","lat":42.02130351804058,"lon":-93.6520254875028,"hasAddress":true,\
"address1":"129 Hayward Avenue","address2":"Intermodal Facility","city":"Ames","state":"IA",\
"zip":"50014","trains":[]}
"""

struct StationDisplayNameTests {
    @Test func blankNameFromFeedFallsBackToCity() throws {
        let metadata = try JSONDecoder().decode(StationMetadata.self,
                                                from: Data(amesJSON.utf8))
        let station = TrainTime.Station(stationMetadata: metadata)
        #expect(station.name == nil)
        #expect(station.displayName == "Ames")
        #expect(station.normalizedName == "ames")
    }
    @Test func blankNameAndCityFallBackToCode() {
        let station = TrainTime.Station(name: " ",
                                        code: "AMI",
                                        city: "",
                                        trainIdentifiers: [])
        #expect(station.name == nil)
        #expect(station.city == nil)
        #expect(station.displayName == "AMI")
        #expect(station.normalizedName == nil)
    }
    @Test func nameWinsWhenFeedHasOne() {
        let station = TrainTime.Station(name: "Utica",
                                        code: "UCA",
                                        city: "Utica",
                                        trainIdentifiers: [])
        #expect(station.displayName == "Utica")
        #expect(station.normalizedName == "utica")
    }
    @Test func rowTitleIsNeverBlank() {
        let row = StationRow(station: TrainTime.Station(name: " ",
                                                        code: "AMI",
                                                        city: "Ames",
                                                        trainIdentifiers: []))
        #expect(row.title == "Ames")
        #expect(row.normalizedTitle() == "ames")
    }
    @Test func stationWithoutNameSortsByWhatItShows() {
        let ames = StationRow(station: TrainTime.Station(name: " ",
                                                         code: "AMI",
                                                         city: "Ames",
                                                         trainIdentifiers: []))
        let albany = StationRow(station: TrainTime.Station(name: "Albany",
                                                           code: "ALB",
                                                           trainIdentifiers: []))
        #expect([ames, albany].sorted().map(\.title) == ["Albany", "Ames"])
    }
    @Test func stationWithoutNameIsFoundByCity() {
        let ames = StationRow(station: TrainTime.Station(name: " ",
                                                         code: "AMI",
                                                         city: "Ames",
                                                         trainIdentifiers: []))
        let utica = StationRow(station: .ucaFixture)
        #expect([utica, ames].search(query: "ames").map(\.title) == ["Ames"])
    }
}
