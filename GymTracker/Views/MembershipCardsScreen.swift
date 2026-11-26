//
//  MembershipCardsScreen.swift
//  GymTracker
//
//  Per-gym card list, capture/import, review, selection, default, and deletion.
//

import SwiftUI
import PhotosUI
import UniformTypeIdentifiers
import UIKit

@MainActor
struct MembershipCardsScreen: View {
    @Environment(AppState.self) private var app
    @Environment(\.dismiss) private var dismiss

    @State private var selectedPhoto: PhotosPickerItem?
    @State private var showingCamera = false
    @State private var showingFiles = false
    @State private var isProcessing = false
    @State private var importError: String?
    @State private var draft: MembershipCardDraft?
    @State private var editingCard: MembershipCard?
    @State private var cardToDelete: MembershipCard?

    var body: some View {
        List {
            if app.membershipCards.isEmpty {
                ContentUnavailableView("No membership cards",
                                       systemImage: "creditcard",
                                       description: Text("Scan a card, choose an image, or enter an ID."))
            } else {
                Section("Cards for \(app.gym?.name ?? "this gym")") {
                    ForEach(app.membershipCards) { card in
                        HStack {
                            Button {
                                app.selectMembershipCard(card)
                                dismiss()
                            } label: {
                                HStack {
                                    Image(systemName: card.imageData == nil ? "barcode" : "creditcard")
                                        .foregroundStyle(.secondary)
                                    VStack(alignment: .leading) {
                                        Text(card.label)
                                            .font(.body)
                                        if let membershipID = card.membershipID {
                                            Text(membershipID)
                                                .font(.footnote)
                                                .foregroundStyle(.secondary)
                                                .lineLimit(1)
                                        } else {
                                            Text("Image only")
                                                .font(.footnote)
                                                .foregroundStyle(.secondary)
                                        }
                                        if card.isDefault {
                                            Text("Default")
                                                .font(.caption)
                                                .foregroundStyle(.tint)
                                        }
                                    }
                                    Spacer()
                                    if app.displayedMembershipCard?.id == card.id {
                                        Image(systemName: "checkmark")
                                            .accessibilityLabel("Selected")
                                    }
                                }
                            }
                            .buttonStyle(.plain)

                            Menu {
                                if !card.isDefault {
                                    Button("Set as default", systemImage: "star") {
                                        app.setDefaultMembershipCard(card)
                                    }
                                }
                                Button("Edit card", systemImage: "pencil") {
                                    editingCard = card
                                }
                                Button("Delete card", systemImage: "trash", role: .destructive) {
                                    cardToDelete = card
                                }
                            } label: {
                                Label("Card options", systemImage: "ellipsis.circle")
                                    .labelStyle(.iconOnly)
                            }
                        }
                    }
                }
            }

            Section("Add a card") {
                Button("Scan card with camera", systemImage: "camera") {
                    guard UIImagePickerController.isSourceTypeAvailable(.camera) else {
                        importError = "The camera is unavailable on this device. Choose an image instead."
                        return
                    }
                    showingCamera = true
                }

                PhotosPicker(selection: $selectedPhoto, matching: .images) {
                    Label("Choose from Photos", systemImage: "photo")
                }

                Button("Choose image from Files", systemImage: "folder") {
                    showingFiles = true
                }

                Button("Enter membership ID", systemImage: "keyboard") {
                    draft = MembershipCardDraft(imageData: nil, detectedID: nil,
                                                symbology: "code128", textCandidates: [],
                                                source: "manual")
                }
            }

            if isProcessing {
                Section {
                    ProgressView("Reading card image")
                }
            }
        }
        .navigationTitle("Membership cards")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $showingCamera) {
            CardCameraView(
                onCapture: { data in
                    showingCamera = false
                    processImage(data, source: "camera")
                },
                onCancel: { showingCamera = false }
            )
            .ignoresSafeArea()
        }
        .sheet(item: $draft) { draft in
            MembershipCardEditorScreen(draft: draft)
        }
        .sheet(item: $editingCard) { card in
            MembershipCardEditorScreen(card: card)
        }
        .fileImporter(isPresented: $showingFiles, allowedContentTypes: [.image]) { result in
            switch result {
            case .success(let url):
                let access = url.startAccessingSecurityScopedResource()
                defer { if access { url.stopAccessingSecurityScopedResource() } }
                do {
                    let data = try Data(contentsOf: url)
                    processImage(data, source: "files")
                } catch {
                    importError = "Could not open the selected image."
                }
            case .failure:
                importError = "Could not open the selected image."
            }
        }
        .onChange(of: selectedPhoto) { _, photo in
            guard let photo else { return }
            Task {
                do {
                    guard let data = try await photo.loadTransferable(type: Data.self) else {
                        importError = "Could not load that photo."
                        return
                    }
                    processImage(data, source: "photos")
                } catch {
                    importError = "Could not load that photo."
                }
                selectedPhoto = nil
            }
        }
        .alert("Card import failed", isPresented: Binding(
            get: { importError != nil },
            set: { if !$0 { importError = nil } }
        )) {
            Button("OK", role: .cancel) { importError = nil }
        } message: {
            Text(importError ?? "Please try another image.")
        }
        .alert("Delete membership card?", isPresented: Binding(
            get: { cardToDelete != nil },
            set: { if !$0 { cardToDelete = nil } }
        )) {
            Button("Delete", role: .destructive) {
                if let cardToDelete { app.deleteMembershipCard(cardToDelete) }
                cardToDelete = nil
            }
            Button("Cancel", role: .cancel) { cardToDelete = nil }
        } message: {
            Text("This removes the card and its image from this gym. If it is the default, another card becomes the default.")
        }
    }

    private func processImage(_ data: Data, source: String) {
        guard data.count <= 25_000_000 else {
            importError = "This image is too large. Choose an image under 25 MB."
            return
        }
        isProcessing = true
        Task {
            defer { isProcessing = false }
            do {
                let result = try await CardImageAnalyzer.analyze(data)
                draft = MembershipCardDraft(imageData: result.imageData,
                                            detectedID: result.membershipID,
                                            symbology: result.symbology,
                                            textCandidates: result.textCandidates,
                                            source: source)
            } catch {
                importError = error.localizedDescription
            }
        }
    }
}

struct MembershipCardDraft: Identifiable {
    let id = UUID()
    let imageData: Data?
    let detectedID: String?
    let symbology: String?
    let textCandidates: [String]
    let source: String
}

@MainActor
private struct MembershipCardEditorScreen: View {
    @Environment(AppState.self) private var app
    @Environment(\.dismiss) private var dismiss

    let card: MembershipCard?
    let draft: MembershipCardDraft?
    @State private var label: String
    @State private var membershipID: String

    init(draft: MembershipCardDraft) {
        self.card = nil
        self.draft = draft
        _label = State(initialValue: "")
        _membershipID = State(initialValue: draft.detectedID ?? "")
    }

    init(card: MembershipCard) {
        self.card = card
        self.draft = nil
        _label = State(initialValue: card.label)
        _membershipID = State(initialValue: card.membershipID ?? "")
    }

    var body: some View {
        NavigationStack {
            Form {
                if let data = draft?.imageData ?? card?.imageData,
                   let image = UIImage(data: data) {
                    Section("Card image") {
                        Image(uiImage: image)
                            .resizable()
                            .scaledToFit()
                            .frame(maxWidth: .infinity)
                        Text("The original image is saved for front-desk display. Some scanners may not read a photo.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }

                Section("Membership details") {
                    TextField("Card name (optional)", text: $label)
                    TextField("Membership ID", text: $membershipID)
                        .textInputAutocapitalization(.characters)
                        .autocorrectionDisabled()
                    if draft?.imageData != nil {
                        Text("Check the detected ID against your card and correct it if needed.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }

                if let candidates = draft?.textCandidates, !candidates.isEmpty {
                    Section("Text found on card") {
                        ForEach(candidates, id: \.self) { candidate in
                            Button(candidate) { membershipID = candidate }
                        }
                    }
                }
            }
            .navigationTitle(card == nil ? "Review card" : "Edit card")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        let success: Bool
                        if let card {
                            success = app.updateMembershipCard(card, label: label,
                                                               membershipID: membershipID)
                        } else if let draft {
                            success = app.addMembershipCard(label: label,
                                                            membershipID: membershipID,
                                                            symbology: draft.symbology,
                                                            imageData: draft.imageData,
                                                            source: draft.source)
                        } else {
                            success = false
                        }
                        if success { dismiss() }
                    }
                    .disabled(membershipID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                              && (draft?.imageData ?? card?.imageData) == nil)
                }
            }
        }
    }
}
