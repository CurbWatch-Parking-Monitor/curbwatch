import Foundation
import Testing
import UIKit
@testable import CurbWatch

@MainActor
@Suite struct ProfileTests {
    @Test func changingTheAvatarPreservesContactDetailsAfterRelaunch() throws {
        let file = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        let store = ProfileStore(file: file)
        #expect(store.current == DriverProfile())
        #expect(ParkingIcon.allCases.count == 10)
        var draft = DriverProfile(name: "  Alex Driver ", email: " alex+car@example.org ")
        for icon in ParkingIcon.allCases {
            draft.avatar = .icon(icon)
            try store.save(draft)
            let saved = ProfileStore(file: file).current
            #expect(saved.name == "Alex Driver")
            #expect(saved.email == "alex+car@example.org")
            #expect(saved.avatar == .icon(icon))
        }
        try store.save(DriverProfile())
        #expect(ProfileStore(file: file).current == DriverProfile())
    }

    @Test func emailIsOptionalAndRejectsCommonTypos() {
        #expect(DriverProfile().validEmail)
        #expect(DriverProfile(email: " alex+car@example.org ").validEmail)
        for address in ["alex", "@city.org", "alex@", "a@@b.com", "a@b.", "a@.org", "a b@example.org"] {
            #expect(!DriverProfile(email: address).validEmail)
        }
    }

    @Test func photoStaysInsideTheCropAndExportsASquare() async throws {
        let source = UIGraphicsImageRenderer(size: CGSize(width: 80, height: 120)).pngData { context in
            UIColor.blue.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 80, height: 120))
        }
        let photo = try #require(await ProfilePhoto.read(source))
        for offset in [-100.0, 0, 100] {
            let frame = photo.frame(zoom: 2, offset: CGSize(width: offset, height: offset))
            #expect(frame.contains(CGRect(x: 0, y: 0, width: 1, height: 1)))
        }
        let data = photo.jpeg(frame: photo.frame(zoom: 1, offset: .zero))
        let image = try #require(UIImage(data: data))
        #expect(image.size == CGSize(width: 512, height: 512))
        #expect(await ProfilePhoto.read(Data()) == nil)

        let file = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        let store = ProfileStore(file: file)
        try store.save(DriverProfile(avatar: .photo(data)))
        #expect(ProfileStore(file: file).current.avatar == .photo(data))
        try store.save(DriverProfile(avatar: .icon(.meter)))
        #expect(ProfileStore(file: file).current.avatar == .icon(.meter))
    }
}
