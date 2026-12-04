import SwiftUI

/// About & Licenses, on every platform: what Formwerk is, where its source is, and the full texts of
/// every licence it ships with (required by the LGPL for Open CASCADE and by the OFL for the font).
struct AboutView: View {
    private var version: String {
        let v = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
        let b = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? ""
        return "\(v) (\(b))"
    }

    var body: some View {
        Form {
            Section {
                HStack(spacing: 14) {
                    Image("LogoCube").resizable().scaledToFit().frame(width: 52, height: 52)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: "Formwerk").font(Theme.title(22, weight: .semibold))
                        Text("Version \(version)").font(.caption).foregroundStyle(.secondary)
                    }
                }
                Text("Formwerk is open source (MPL-2.0).")
                Link("Source code", destination: URL(string: "https://github.com/Yves1gif/formwerk")!)
            }
            Section {
                licence("Formwerk", "Mozilla Public License 2.0", file: "Formwerk-MPL-2.0")
                licence("Open CASCADE Technology 7.9.3", "LGPL 2.1", file: "OCCT-LGPL-2.1")
                licence("Open CASCADE Technology 7.9.3", "Open CASCADE exception to the LGPL", file: "OCCT-LGPL-Exception")
                licence("Space Grotesk", "SIL Open Font License 1.1", file: "SpaceGrotesk-OFL-1.1")
            } header: {
                Text("Licenses")
            } footer: {
                Text("Open CASCADE Technology is used unmodified and linked into the app. Because Formwerk's complete source and build scripts are public, you can rebuild the app with your own version of the library.")
            }
            Section {
                Link("Open CASCADE source", destination: URL(string: "https://github.com/Open-Cascade-SAS/OCCT")!)
                Link("Space Grotesk source", destination: URL(string: "https://github.com/floriankarsten/space-grotesk")!)
            }
        }
        .formStyle(.grouped)
        .navigationTitle(Text("About & Licenses"))
    }

    private func licence(_ name: String, _ licence: LocalizedStringKey, file: String) -> some View {
        NavigationLink {
            LicenceText(file: file).navigationTitle(Text(verbatim: name))
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: name)
                Text(licence).font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

/// One bundled licence text, shown as-is (licence texts stay in English, as published).
private struct LicenceText: View {
    let file: String

    var body: some View {
        ScrollView {
            Text(verbatim: text)
                .font(.system(.footnote, design: .monospaced))
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding()
        }
    }

    private var text: String {
        guard let url = Bundle.main.url(forResource: file, withExtension: "txt"),
              let s = try? String(contentsOf: url, encoding: .utf8) else { return file }
        return s
    }
}
