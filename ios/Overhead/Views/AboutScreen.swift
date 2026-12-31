import SwiftUI

struct AboutScreen: View {
    let catalog: Catalog

    private var version: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
    }

    private var unsized: String {
        let n = catalog.satellites.count(where: { !$0.sizeKnown })
        return n == 0 ? "" : " \(satelliteCount(n)) of unknown size are never drawn."
    }

    var body: some View {
        let age = DataAge(recorded: catalog.orbitsAsOf)
        NavigationStack {
            List {
                Group {
                    Section {
                        LabeledContent("Satellites", value: catalog.satellites.count.formatted())
                        LabeledContent("Researched missions", value: catalog.dossiers.count.formatted())
                        LabeledContent("Orbits recorded", value: catalog.orbitsAsOf.formatted(date: .abbreviated, time: .omitted))
                        UpdateRow()
                    } header: {
                        Text("Your data")
                    } footer: {
                        Text(age.warning ?? "All of this is stored on your phone and works without a connection. When there is one, opening the app gets the latest orbits and any new satellites.")
                            .foregroundStyle(age.level == .fresh ? Color.secondary : Palette.place)
                    }

                    Section("How positions work") {
                        Text("Each satellite's orbit was recorded around the date above. The app predicts where it is now from that record, using the standard SGP4 model.")
                        Text("Predictions for low satellites drift within weeks, because the air drags on them and many change course. High orbits, such as GPS, hold up for longer. Purpose, results and costs do not depend on this.")
                    }

                    Section("How sizes work") {
                        Text("Satellites are drawn at their actual distance from Earth, but \(AppModel.enlargement.formatted()) times bigger than they are, all by the same amount. At their actual size you could not see them from there: even the Space Station would have to be about 100 times bigger to fill one pixel.")
                        Text("To see one at its actual size next to Earth, choose it and tap Zoom in, or pinch. Satellites shrink on the way, and the line under Overhead says how much they are still enlarged. Show actual size turns the enlargement off everywhere.")
                        Text("Size is the longest dimension, such as solar panels from tip to tip, drawn as the width of a plain circle.\(unsized)")
                    }

                    Section("How sure the figures are") {
                        LabeledContent("Published", value: "In an official budget, audit, contract or operator statement")
                        LabeledContent("Reported", value: "In credible trade press, not a primary document")
                        LabeledContent("Estimated", value: "An analyst or press estimate; an order of magnitude")
                        LabeledContent("Undisclosed", value: "The operator does not publish it")
                    }

                    Section {
                        source("CelesTrak", "Orbits, launch records and status", "https://celestrak.org")
                        source("GCAT, Jonathan C. McDowell", "Purpose, owner, maker, mass and size. CC BY 4.0, reworded and combined. As of \(catalog.gcatAsOf)",
                               "https://planet4589.org/space/gcat/")
                        source("CEOS Database", "Instruments on Earth observation missions. CC BY 4.0, shortened",
                               "https://database.eohandbook.com/")
                        source("NASA NSSDCA", "Mission notes", "https://nssdc.gsfc.nasa.gov/nmc/")
                        source("NASA Blue Marble", "The daytime picture of Earth on the globe",
                               "https://science.nasa.gov/earth/earth-observatory/collections/blue-marble/")
                        source("NASA Night Lights 2012", "The night picture of Earth on the globe. By Robert Simmon, NASA Earth Observatory, with data from Chris Elvidge, NOAA",
                               "https://science.nasa.gov/earth/earth-observatory/night-lights-2012-map-79765/")
                        source("Creative Commons BY 4.0", "Licence for the GCAT and CEOS data", "https://creativecommons.org/licenses/by/4.0/")
                    } header: {
                        Text("Sources")
                    } footer: {
                        Text("Costs and results were researched by hand from mission pages, budgets and audits, last reviewed \(catalog.dossiersReviewed). Each mission lists its own sources. None of these organisations endorses this app.")
                    }

                    Section("Privacy") {
                        Text("Overhead collects nothing. Your location and chosen place stay on this phone. If you search for an address, Apple Maps handles that search. Opening the app or tapping Update data downloads public data from GitHub, or from CelesTrak and GCAT if that fails. They see your internet address, as any website does.")
                        Link("Privacy policy", destination: URL(string: "https://goldsteinmarcmd.github.io/overhead/app-privacy.html")!)
                    }

                    Section("App") {
                        LabeledContent("Version", value: version)
                        NavigationLink("satellite.js licence") { LicenceScreen() }
                    }
                }
                .listRowBackground(Palette.surface)
            }
            .appList()
            .navigationTitle("About")
        }
    }

    private func source(_ name: String, _ detail: String, _ url: String) -> some View {
        Link(destination: URL(string: url)!) {
            VStack(alignment: .leading, spacing: 2) {
                Text(name)
                // Not .secondary, which inside a link is a dim version of the link color.
                Text(detail).font(.footnote).foregroundStyle(Color.secondary)
            }
        }
    }
}

private struct LicenceScreen: View {
    var body: some View {
        ScrollView {
            Text("""
            The orbit model in this app is a Swift version of satellite.js.

            The MIT License (MIT)

            Copyright (C) 2013 Shashwat Kandadai, UCSC Jack Baskin School of Engineering

            Permission is hereby granted, free of charge, to any person obtaining a copy of this software and associated documentation files (the "Software"), to deal in the Software without restriction, including without limitation the rights to use, copy, modify, merge, publish, distribute, sublicense, and/or sell copies of the Software, and to permit persons to whom the Software is furnished to do so, subject to the following conditions:

            The above copyright notice and this permission notice shall be included in all copies or substantial portions of the Software.

            THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM, OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE SOFTWARE.
            """)
            .font(.footnote)
            .padding(20)
        }
        .background(Palette.background)
        .navigationTitle("satellite.js")
        .navigationBarTitleDisplayMode(.inline)
    }
}
