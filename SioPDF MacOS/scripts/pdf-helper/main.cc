#include <qpdf/QPDF.hh>
#include <qpdf/QPDFJob.hh>
#include <qpdf/QPDFPageDocumentHelper.hh>
#include <iostream>
#include <iterator>
#include <stdexcept>
#include <string>

// Keep the destination page object so its form fields, links and bookmark targets survive.
static void replacePagePainting(QPDF& destination, QPDF& source, QPDF& stamp, size_t index)
{
    auto pages = QPDFPageDocumentHelper(destination).getAllPages();
    auto replacement = QPDFPageDocumentHelper(source).getAllPages().at(0);
    auto page = pages.at(index).getObjectHandle();
    for (auto key : {"/Contents", "/Resources", "/Group"}) {
        auto value = replacement.getAttribute(key, false);
        if (value.isNull()) {
            page.removeKey(key);
        } else {
            auto ref = value.isIndirect() ? value : source.makeIndirectObject(value);
            page.replaceKey(key, destination.copyForeignObject(ref));
        }
    }
    auto dest = pages.at(index);
    auto resources = dest.getAttribute("/Resources", true);
    if (!resources.isDictionary()) {
        resources = QPDFObjectHandle::newDictionary();
        page.replaceKey("/Resources", resources);
    }
    auto xobjects = resources.getKey("/XObject");
    xobjects = xobjects.isDictionary() ? xobjects.shallowCopy() : QPDFObjectHandle::newDictionary();
    resources.replaceKey("/XObject", xobjects);
    int suffix = 1;
    auto name = resources.getUniqueResourceName("/Folio", suffix);
    auto form = QPDFPageDocumentHelper(stamp).getAllPages().at(0).getFormXObjectForPage(false);
    xobjects.replaceKey(name, destination.copyForeignObject(form));
    dest.addPageContents(destination.newStream("q\n"), true);
    dest.addPageContents(destination.newStream("\nQ\nq " + name + " Do Q\n"), false);
}

int main(int argc, char* argv[])
{
    try {
        std::string json{std::istreambuf_iterator<char>(std::cin), {}};
        QPDFJob job;
        job.initializeFromJson(json);
        if (argc == 1) {
            job.run();
        } else if (argc == 5 && std::string(argv[1]) == "replace-page-painting") {
            auto destination = job.createQPDF();
            if (!destination) { return QPDFJob::EXIT_ERROR; }
            QPDF source;
            source.processFile(argv[3]);
            QPDF stamp;
            stamp.processFile(argv[4]);
            replacePagePainting(*destination, source, stamp, std::stoul(argv[2]));
            job.writeQPDF(*destination);
        } else {
            return QPDFJob::EXIT_ERROR;
        }
        return job.getExitCode();
    } catch (std::exception const& ex) {
        std::cerr << ex.what() << '\n';
        return QPDFJob::EXIT_ERROR;
    }
}
