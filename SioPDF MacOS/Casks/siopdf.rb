cask "siopdf" do
  version "1.3.2"
  sha256 "2c0730aa4c7e8dc67bdf8a4fe77488edb86e7f20df6a2f9c56ea787eae619104"

  url "https://github.com/Kur0sio/SioPDF/releases/download/v#{version}/SioPDF.#{version}.Installer.dmg"
  name "SioPDF"
  desc "Read, edit, and annotate PDF documents"
  homepage "https://github.com/Kur0sio/SioPDF"

  depends_on macos: :ventura

  app "SioPDF.app"
end
