cask "siopdf" do
  version "1.2.0"
  sha256 "c2d37dd1e8858b7a5c1a98c28650377500111eb3dda1c67794199adfeadf5d8e"

  url "https://github.com/Kur0sio/SioPDF/releases/download/#{version}/SioPDF.#{version}.Installer.dmg"
  name "SioPDF"
  desc "Read, edit, and annotate PDF documents"
  homepage "https://github.com/Kur0sio/SioPDF"

  depends_on macos: :ventura

  app "SioPDF.app"
end
