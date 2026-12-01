//
//  ConfigScreen.swift
//  GymTracker
//
//  Long-press the map to drop the gym pin; slider sets the geofence radius
//  (50–80 m). No direction/heading setup. FR-S5: this setup investment is the
//  IKEA effect. Apple-only (SwiftUI / MapKit).
//

import SwiftUI
import MapKit

@MainActor
struct ConfigScreen: View {
    @Environment(AppState.self) private var app
    @State private var pin: CLLocationCoordinate2D?
    @State private var radius: Double = Gym.defaultRadius
    @State private var name: String = ""
    @State private var position: MapCameraPosition = .userLocation(fallback: .automatic)
    @State private var saved = false
    @State private var selectedLocationLabel: String?
    @State private var showingSearch = false
    @State private var isResolvingLocation = false
    @State private var searchError: String?

    var body: some View {
        @Bindable var app = app
        NavigationStack {
            VStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 8) {
                    Button {
                        showingSearch = true
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: "magnifyingglass")
                            Text(selectedLocationLabel ?? "Search gym name or address")
                                .lineLimit(1)
                            Spacer(minLength: 0)
                            Image(systemName: "chevron.right")
                                .font(.caption)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(12)
                        .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 12))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Search gym name or address")

                    if isResolvingLocation {
                        ProgressView("Finding gym location")
                            .font(.footnote)
                    }

                    if let searchError {
                        Text(searchError)
                            .font(.footnote)
                            .foregroundStyle(.red)
                    }

                    if pin != nil {
                        Text("Check the pin is at your gym entrance. Long-press the map to adjust it.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.horizontal)
                .padding(.vertical, 8)

                MapReader { proxy in
                    Map(position: $position) {
                        UserAnnotation()
                        if let pin {
                            Annotation(name.isEmpty ? "Gym" : name, coordinate: pin) {
                                Image(systemName: "mappin.circle.fill")
                                    .font(.title)
                                    .foregroundStyle(.red)
                            }
                            MapCircle(center: pin, radius: radius)
                                .foregroundStyle(.blue.opacity(0.18))
                                .stroke(.blue, lineWidth: 2)
                        }
                    }
                    .mapControls {
                        MapUserLocationButton()
                        MapCompass()
                        MapScaleView()
                    }
                    .simultaneousGesture(
                        LongPressGesture(minimumDuration: 0.5)
                            .sequenced(before: DragGesture(minimumDistance: 0, coordinateSpace: .local))
                            .onEnded { value in
                                if case .second(true, let drag?) = value,
                                   let coordinate = proxy.convert(drag.location, from: .local) {
                                    pin = coordinate
                                    selectedLocationLabel = nil
                                    searchError = nil
                                    saved = false
                                }
                            }
                    )
                    .overlay(alignment: .top) {
                        if pin == nil {
                            Text("Long-press your gym's entrance to drop a pin")
                                .font(.footnote)
                                .padding(8)
                                .background(.thinMaterial, in: Capsule())
                                .padding(.top, 8)
                        }
                    }
                }
                .frame(minHeight: 280)
                .overlay(alignment: .bottom) {
                    if app.gym != nil {
                        NavigationLink {
                            MachineDiscoveryScreen()
                        } label: {
                            Label("Find gym machines", systemImage: "dot.radiowaves.left.and.right")
                        }
                        .buttonStyle(.borderedProminent)
                        .padding(.bottom, 12)
                    }
                }

                Form {
                    Section("Gym") {
                        TextField("Name (e.g. Gold's Arlington)", text: $name)
                        VStack(alignment: .leading) {
                            HStack {
                                Text("Zone radius")
                                Spacer()
                                Text("\(Int(radius)) m").monospacedDigit().foregroundStyle(.secondary)
                            }
                            Slider(value: $radius, in: Gym.minRadius...Gym.maxRadius, step: 1) {
                                Text("Zone radius")
                            } minimumValueLabel: { Text("50") } maximumValueLabel: { Text("80") }
                            Text("Bigger = fewer missed exits, smaller = fewer false check-ins.")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    Section("Positions") {
                        if app.gym != nil {
                            NavigationLink {
                                PositionsScreen()
                            } label: {
                                Label("Positions & tracking", systemImage: "figure.walk.motion")
                            }
                        } else {
                            Text("Save your gym before adding positions.")
                                .foregroundStyle(.secondary)
                        }
                    }
                    Section("Workouts") {
                        NavigationLink {
                            WorkoutDraftsScreen()
                        } label: {
                            Label("Workout drafts", systemImage: "text.alignleft")
                        }
                    }
                    Section("Membership") {
                        if app.gym != nil {
                            NavigationLink {
                                MembershipCardsScreen()
                            } label: {
                                Label("Manage membership cards", systemImage: "creditcard")
                            }
                        } else {
                            Text("Save your gym, then add or scan a membership card.")
                                .foregroundStyle(.secondary)
                        }
                    }
                    Section("Check-in") {
                        Toggle("Automatic check-in", isOn: $app.autoCheckInEnabled)
                        Stepper("Check-in wait: \(app.autoCheckInDelayMinutes) min",
                                value: $app.autoCheckInDelayMinutes, in: 1...30)
                        Stepper("Check-out wait: \(app.autoCheckOutDelayMinutes) min",
                                value: $app.autoCheckOutDelayMinutes, in: 1...30)
                        Text("With Always location access, automatic check-in waits inside the gym area for the selected time. Automatic check-out waits outside for the selected time and requires driving evidence. You can always check in or out manually. iOS may deliver background updates later.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    Section("Apple Health") {
                        Toggle("Save session time as a workout", isOn: $app.healthWriteEnabled)
                    }
                    Section {
                        Button(saved ? "Saved ✓" : "Save gym") {
                            guard let pin else { return }
                            saved = app.saveGym(name: name.isEmpty ? "My Gym" : name,
                                                latitude: pin.latitude, longitude: pin.longitude,
                                                radiusMeters: radius)
                        }
                        .disabled(pin == nil)
                    }
                    Section {
                        Text(buildLabel)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .navigationTitle("Gym setup")
            .navigationBarTitleDisplayMode(.inline)
            .onAppear(perform: load)
            .sheet(isPresented: $showingSearch) {
                GymSearchSheet(onSelect: select)
                    .presentationDetents([.large])
            }
            .onChange(of: app.healthWriteEnabled) { _, enabled in
                if enabled {
                    Task {
                        let ok = await HealthWriter.requestAuthorization()
                        if !ok { app.healthWriteEnabled = false }
                    }
                }
            }
        }
    }

    private var buildLabel: String {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "—"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "—"
        return "Version \(version) (\(build))"
    }

    private func select(_ completion: MKLocalSearchCompletion) {
        let label = [completion.title, completion.subtitle]
            .filter { !$0.isEmpty }
            .joined(separator: ", ")
        selectedLocationLabel = label
        showingSearch = false
        searchError = nil
        isResolvingLocation = true

        Task {
            defer { isResolvingLocation = false }
            do {
                let request = MKLocalSearch.Request(completion: completion)
                let response = try await MKLocalSearch(request: request).start()
                guard let item = response.mapItems.first else {
                    searchError = "No location found. Try another result or place the pin on the map."
                    return
                }
                pin = item.placemark.coordinate
                name = item.name ?? completion.title
                position = .region(MKCoordinateRegion(center: item.placemark.coordinate,
                                                      latitudinalMeters: 400,
                                                      longitudinalMeters: 400))
                saved = false
            } catch {
                searchError = "Could not find that location. Check your connection or place the pin on the map."
            }
        }
    }

    private func load() {
        guard let gym = app.gym else { return }
        pin = gym.coordinate
        radius = gym.radiusMeters
        name = gym.name
        position = .region(MKCoordinateRegion(center: gym.coordinate,
                                              latitudinalMeters: 400, longitudinalMeters: 400))
        saved = true
    }
}

@MainActor
private struct GymSearchSheet: View {
    @Environment(\.dismiss) private var dismiss
    let onSelect: (MKLocalSearchCompletion) -> Void

    @State private var query = ""
    @State private var search = GymLocationSearch()
    @FocusState private var searchFocused: Bool

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                TextField("Gym name or street address", text: $query)
                    .textFieldStyle(.roundedBorder)
                    .textInputAutocapitalization(.words)
                    .autocorrectionDisabled()
                    .focused($searchFocused)
                    .padding()

                if let error = search.error {
                    Text(error)
                        .font(.footnote)
                        .foregroundStyle(.red)
                        .padding(.horizontal)
                }

                if query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    ContentUnavailableView("Find your gym",
                                           systemImage: "magnifyingglass",
                                           description: Text("Type a gym name or street address."))
                } else if search.results.isEmpty && search.isSearching {
                    ProgressView("Looking for matches")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if search.results.isEmpty {
                    ContentUnavailableView("No matches",
                                           systemImage: "mappin.slash",
                                           description: Text("Try a fuller name or street address."))
                } else {
                    List(search.results.prefix(10), id: \.self) { completion in
                        Button {
                            onSelect(completion)
                        } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(completion.title)
                                    .font(.body)
                                if !completion.subtitle.isEmpty {
                                    Text(completion.subtitle)
                                        .font(.footnote)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.vertical, 4)
                        }
                    }
                    .listStyle(.plain)
                }
            }
            .navigationTitle("Find your gym")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
            .onAppear { searchFocused = true }
            .onChange(of: query) { _, value in search.update(value) }
            .onDisappear { search.clear() }
        }
    }
}

@MainActor
@Observable
private final class GymLocationSearch: NSObject, MKLocalSearchCompleterDelegate {
    private let completer = MKLocalSearchCompleter()
    private(set) var results: [MKLocalSearchCompletion] = []
    private(set) var isSearching = false
    private(set) var error: String?

    override init() {
        super.init()
        completer.resultTypes = [.address, .pointOfInterest]
        completer.delegate = self
    }

    func update(_ query: String) {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        error = nil
        guard !trimmed.isEmpty else {
            clear()
            return
        }
        results = []
        isSearching = true
        completer.queryFragment = trimmed
    }

    func clear() {
        completer.cancel()
        results = []
        isSearching = false
        error = nil
    }

    func completerDidUpdateResults(_ completer: MKLocalSearchCompleter) {
        results = completer.results
        isSearching = false
    }

    func completer(_ completer: MKLocalSearchCompleter, didFailWithError error: any Error) {
        results = []
        isSearching = false
        self.error = "Search is unavailable. Check your connection or place the pin on the map."
    }
}
