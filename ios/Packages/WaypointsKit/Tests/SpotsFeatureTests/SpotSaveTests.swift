import SwiftUI
import Testing
import UIKit
@testable import Core
@testable import SpotsFeature

/// A 300x200 photo with nothing Vision would call a plate or a face.
@MainActor private func plain() -> UIImage {
    let format = UIGraphicsImageRendererFormat()
    format.scale = 1
    return UIGraphicsImageRenderer(size: CGSize(width: 300, height: 200), format: format).image { ctx in
        UIColor.darkGray.setFill(); ctx.fill(CGRect(x: 0, y: 0, width: 300, height: 200))
    }
}

/// A white plate with big black characters on a dark background, as a camera would see it.
@MainActor private func plate() -> UIImage {
    let format = UIGraphicsImageRendererFormat()
    format.scale = 1
    return UIGraphicsImageRenderer(size: CGSize(width: 1200, height: 800), format: format).image { ctx in
        UIColor.darkGray.setFill(); ctx.fill(CGRect(x: 0, y: 0, width: 1200, height: 800))
        UIColor.white.setFill(); ctx.fill(CGRect(x: 300, y: 450, width: 600, height: 160))
        ("7ABC123" as NSString).draw(at: CGPoint(x: 340, y: 470), withAttributes: [
            .font: UIFont.monospacedSystemFont(ofSize: 110, weight: .bold), .foregroundColor: UIColor.black,
        ])
    }
}

@MainActor
@Suite(.serialized) struct SpotSaveTests {
    let miata = SpotFlow.PickedModel(make: "Mazda", model: "MX-5 Miata", id: 109, year: 1991)

    @Test func pickedModelLabelsWithAndWithoutAYear() {
        #expect(miata.label == "1991 Mazda MX-5 Miata")
        #expect(SpotFlow.PickedModel(make: "Mazda", model: "RX-7", id: 1, year: nil).label == "Mazda RX-7")
        #expect(SpotAction().symbol == "camera" && SpotAction().order == 40 && SpotAction().title == "Spot a car")
    }

    @Test func aPlateShapedTextRegionIsFoundAndBlurred() async throws {
        let image = plate()
        let boxes = await PlateBlur.detect(try #require(image.cgImage))
        let box = try #require(boxes.first, "Vision found no plate")
        // Top-left origin: the plate sits in the lower half of the photo, and the box is grown past it.
        #expect(box.rect.midY > 0.5 && box.rect.midY < 0.9)
        #expect(box.rect.width > 0.4)
        #expect(PlateBlur.apply(boxes, to: image) !== image)
    }

    @Test func addToCollectionSavesAndShowsTheCount() async throws {
        let store = PreviewStore()
        let env = makeEnv(store)
        let w = await render(SpotFlow(env: env, photo: plain(), model: miata), for: 0.8)
        #expect(await until { shows("1991 Mazda MX-5 Miata", in: w) }, "\(dump(w))")
        var saved = false
        for _ in 0..<5 where !saved {
            _ = await tap("Add to collection", in: w, settle: 0.5)
            saved = await until(2) { shows("spotted", in: w) }
        }
        #expect(saved, "\(dump(w))")
        #expect(try await store.spots(by: PreviewSeed.me).contains { $0.catalogModelID == 109 && $0.year == 1991 })
        #expect(await tap("Done", in: w))
    }

    @Test func aFailedSaveSaysWhyAndKeepsTheReview() async {
        let w = await render(SpotFlow(env: makeEnv(PreviewStore(signedIn: false)), photo: plain(), model: miata), for: 0.8)
        var failed = false
        for _ in 0..<5 where !failed {
            _ = await tap("Add to collection", in: w, settle: 0.5)
            failed = await until(2) { shows("Couldn't add it", in: w) }
        }
        #expect(failed, "\(dump(w))")
        #expect(shows("Change", in: w))
        #expect(await tap("Change", in: w))
    }

    @Test func theCameraReportsAPhotoOrACancel() {
        var got: [UIImage?] = []
        let coordinator = CameraView { got.append($0) }.makeCoordinator()
        let picker = UIImagePickerController()
        let image = plain()
        coordinator.imagePickerController(picker, didFinishPickingMediaWithInfo: [.originalImage: image])
        coordinator.imagePickerControllerDidCancel(picker)
        #expect(got.count == 2 && got[0] === image && got[1] == nil)
    }
}
