// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "SioPDF",
    platforms: [.macOS(.v13)],
    targets: [
        .executableTarget(
            name: "SioPDF", path: ".",
            exclude: ["SioPDF.xcodeproj", "scripts", "Tests", "Info.plist", "README.md", "RELEASING.md", "Resources/Folio.icns"],
            sources: ["Sources/SioPDF"], resources: [.copy("Resources/QPDF"), .copy("Resources/PhotoEditingTutorial.mp4"), .copy("Resources/PrintedAnswersTutorial.mp4"), .copy("Resources/InterfaceTranslations.json")]
        ),
        .testTarget(name: "SioPDFTests", dependencies: ["SioPDF"], resources: [.copy("Fixtures")])
    ]
)
