import SwiftUI
import MapKit
import OSLog

@MainActor
struct LearnEvidenceMap: View {
    @Environment(AppState.self) private var app
    let session: LearnSession
    @State private var camera: MapCameraPosition = .automatic

    private var segments: [[LearnSample]] {
        LearningAnalyzer.pathSegments(session.samples)
    }

    private var fixes: [LearnSample] {
        segments.flatMap { $0 }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Map(position: $camera) {
                if let gym = app.gym {
                    Annotation(gym.name, coordinate: gym.coordinate) {
                        Image(systemName: "building.2.crop.circle")
                            .foregroundStyle(.blue)
                    }
                }
                ForEach(segments.indices, id: \.self) { index in
                    let coordinates = segments[index].compactMap { sample -> CLLocationCoordinate2D? in
                        guard let latitude = sample.latitude, let longitude = sample.longitude else { return nil }
                        return CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
                    }
                    if coordinates.count > 1 {
                        MapPolyline(coordinates: coordinates)
                            .stroke(.orange, lineWidth: 4)
                    }
                }
                if let first = fixes.first,
                   let latitude = first.latitude, let longitude = first.longitude {
                    Annotation("First reliable fix", coordinate: CLLocationCoordinate2D(latitude: latitude, longitude: longitude)) {
                        Image(systemName: "circle.fill")
                            .foregroundStyle(.green)
                    }
                }
                if let last = fixes.last, fixes.count > 1,
                   let latitude = last.latitude, let longitude = last.longitude {
                    Annotation("Last reliable fix", coordinate: CLLocationCoordinate2D(latitude: latitude, longitude: longitude)) {
                        Image(systemName: "circle.fill")
                            .foregroundStyle(.red)
                    }
                }
            }
            .frame(height: 330)
            .clipShape(RoundedRectangle(cornerRadius: 12))

            if fixes.isEmpty {
                ContentUnavailableView("No reliable trail", systemImage: "location.slash",
                                       description: Text("Indoor location fixes were missing or too imprecise to draw your path."))
            } else {
                Text("\(fixes.count) reliable location fixes · \(max(0, segments.count - 1)) gaps in the trail")
                    .font(.subheadline)
                if let first = fixes.first, let last = fixes.last {
                    Text("First: \(first.time.formatted(date: .omitted, time: .standard)) · Last: \(last.time.formatted(date: .omitted, time: .standard))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Text("This outdoor map shows only fixes reported within 10 m accuracy. Background delivery may be delayed. It cannot identify an indoor machine or trace a treadmill stride.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        .padding()
        .navigationTitle("Learn Mode path")
        .onAppear {
            if fixes.isEmpty, let gym = app.gym {
                camera = .region(MKCoordinateRegion(center: gym.coordinate,
                                                    span: MKCoordinateSpan(latitudeDelta: 0.003,
                                                                           longitudeDelta: 0.003)))
            }
            LearnModeLog.logger.info("evidence_map_opened reliable_fixes=\(self.fixes.count) segments=\(self.segments.count)")
        }
    }
}
