//
//  MembershipCard.swift
//  GymTracker
//
//  Local membership card data. Cards belong to a specific saved gym.
//

import Foundation
import SwiftData

@Model
final class MembershipCard {
    @Attribute(.unique) var id: UUID
    var gymID: UUID
    var label: String
    var membershipID: String?
    var barcodeSymbology: String?
    @Attribute(.externalStorage) var imageData: Data?
    var isDefault: Bool
    var source: String
    var createdAt: Date

    init(id: UUID = UUID(), gymID: UUID, label: String, membershipID: String?,
         barcodeSymbology: String?, imageData: Data?, isDefault: Bool,
         source: String, createdAt: Date = .now) {
        self.id = id
        self.gymID = gymID
        self.label = label
        self.membershipID = membershipID
        self.barcodeSymbology = barcodeSymbology
        self.imageData = imageData
        self.isDefault = isDefault
        self.source = source
        self.createdAt = createdAt
    }
}
