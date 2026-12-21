import Testing
import MVFoundation
import MVReading

@Test func openTargetsNormalizeAndDeduplicate() {
    let root = Location(root: .local)
    let a = root.appending("a")
    let b = root.appending("b")
    let image = a.appending("1.jpg")
    let video = a.appending("2.mp4")
    let archive = root.appending("x.zip")
    #expect(OpenTarget.normalize([(image, .image)]) == [OpenTarget(book: a, page: image)])
    #expect(OpenTarget.normalize([(video, .video)]) == [OpenTarget(book: a, page: video)])
    #expect(OpenTarget.normalize([(image, .image), (video, .video), (b.appending("3.jpg"), .image)]) == [OpenTarget(book: a, page: image), OpenTarget(book: b, page: b.appending("3.jpg"))])
    #expect(OpenTarget.normalize([(a, .directory), (image, .image), (archive, .archive(.zip))]) == [OpenTarget(book: a, page: nil), OpenTarget(book: archive, page: nil)])
    #expect(OpenTarget.normalize([(root, .image), (b, .other)]).isEmpty)
}
