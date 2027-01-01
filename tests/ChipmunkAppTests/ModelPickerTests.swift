import Foundation
import Testing
@testable import ChipmunkApp
import ChipmunkCore

private final class ModelPickerStub: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let path = request.url?.path ?? ""
        let body: String
        if path.hasSuffix("/picker/models") {
            body = """
            {"data":[
                {"id":"Huihui-Qwen3.5-4B-Claude-4.6-Opus-abliterated-4bit"},
                {"id":"Huihui-Qwen3.5-4B-Claude-4.6-Opus-abliterated-8bit"},
                {"id":"Chip-Rehearsal-Alt"}
            ]}
            """
        } else if path.hasSuffix("/effort/models") {
            body = """
            {"data":[
                {"id":"Huihui-Qwen3.5-4B-Claude-4.6-Opus-abliterated-4bit",
                 "reasoning_effort_levels":["low","medium","xhigh"],
                 "default_reasoning_effort":"low"}
            ]}
            """
        } else {
            body = #"{"data":[]}"#
        }
        let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

struct ModelPickerTests {
    private let long4Bit = "Huihui-Qwen3.5-4B-Claude-4.6-Opus-abliterated-4bit"
    private let long8Bit = "Huihui-Qwen3.5-4B-Claude-4.6-Opus-abliterated-8bit"

    private func connect(_ model: ChatViewModel, path: String) async {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [ModelPickerStub.self]
        let session = URLSession(configuration: config)
        await model.applyEndpoint(LocalAPIEndpoint("http://localhost:1234/\(path)"), session: session)
        session.invalidateAndCancel()
    }

    @MainActor
    @Test func pickerContentPreservesFullNamesAndDistinguishesSimilarOptions() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let model = ChatViewModel(store: SessionStore(directory: directory), autoLoad: false)
        await connect(model, path: "picker")

        #expect(model.selectedModel == long4Bit)
        #expect(ModelPickerText.regularTitle(selectedModel: long4Bit) == long4Bit)
        #expect(ModelPickerText.chipTitle(available: true, modelID: long4Bit) == long4Bit)
        #expect(ModelPickerText.regularSummary(name: long4Bit, effort: "Extra high")
                == "\(long4Bit) · Extra high")

        let content = ModelPickerListContent(models: model.models, selectedModel: model.selectedModel)
        #expect(content.title == "Local models")
        #expect(content.emptyMessage == "No models available")
        #expect(content.selectedModel == long4Bit)
        #expect(content.options == [long4Bit, long8Bit, "Chip-Rehearsal-Alt"])
        #expect(Set(content.options).count == content.options.count)
        #expect(content.options[0].hasSuffix("4bit"))
        #expect(content.options[1].hasSuffix("8bit"))

        // Compact rows stay at a fixed truncated height; the popup grows with
        // the catalog only up to its cap, then scrolls. Full names remain
        // available via hover and accessibility.
        #expect(ModelMenuPopover.rowHeight == 30)
        #expect(ModelMenuPopover.listHeight(for: content.options) == 96)
        #expect(ModelMenuPopover.listHeight(for: content.options) <= ModelMenuPopover.listMaxHeight)
        #expect(ModelMenuPopover.listHeight(for: Array(repeating: long4Bit, count: 10))
                == ModelMenuPopover.listMaxHeight)
        #expect(ModelMenuPopover.listHeight(for: []) == 0)

        // Each picker can select a different model without losing either
        // full identifier.
        model.selectedModel = long8Bit
        model.chip.modelID = "Chip-Rehearsal-Alt"
        let regular = ModelPickerListContent(models: model.models, selectedModel: model.selectedModel)
        let chip = ModelPickerListContent(models: model.models, selectedModel: model.chip.modelID)
        #expect(regular.selectedModel == long8Bit)
        #expect(chip.selectedModel == "Chip-Rehearsal-Alt")
        #expect(model.canPickModel)
    }

    @MainActor
    @Test func pickerIsUnavailableUntilACustomProviderIsConfigured() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let model = ChatViewModel(store: SessionStore(directory: directory), autoLoad: false)

        #expect(!model.canPickModel)
        #expect(ModelPickerText.regularTitle(selectedModel: "") == "Choose model")
        #expect(ModelPickerText.chipTitle(available: false, modelID: "") == "Choose a model")
        #expect(ModelPickerText.chipTitle(available: false, modelID: long4Bit) == "Choose a model")
        let empty = ModelPickerListContent(models: model.models, selectedModel: model.selectedModel)
        #expect(empty.options.isEmpty)
        #expect(empty.emptyMessage == "No models available")

        await connect(model, path: "picker")
        #expect(model.canPickModel)
        #expect(!model.models.isEmpty)
    }

    @Test func appleRouteHasExplicitNameAndTruthfulAvailability() {
        #expect(ModelPickerText.regularTitle(selectedModel: AppleOnDevice.modelID) == "Apple Intelligence")
        #expect(ModelPickerText.chipTitle(available: true, modelID: AppleOnDevice.modelID) == "Apple Intelligence")
        #expect(ModelPickerText.appleDetail(available: true).contains("No server or API key"))
        #expect(ModelPickerText.appleDetail(available: false) == AppleOnDevice.Issue.unavailable.localizedDescription)
    }

    @MainActor
    @Test func explicitApplePickerSelectionPreservesOtherProviderDrafts() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let model = ChatViewModel(store: SessionStore(directory: directory), autoLoad: false)
        #expect(model.canChooseProviderModel)
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [ModelPickerStub.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        await model.applyEndpoint(LocalAPIEndpoint("http://localhost:1234/picker"), session: session)
        let local = model.endpoint
        model.selectedModel = long8Bit
        model.chip.modelID = "Chip-Rehearsal-Alt"
        model.draftPrompt = "Regular draft"
        model.chip.draft = "Chip draft"
        await model.chooseAppleModel(forChip: false)
        if AppleOnDevice.available {
            #expect(model.endpoint == .onDevice)
            #expect(model.selectedModel == AppleOnDevice.modelID)
            #expect(model.savedLocalEndpoint == local)
            #expect(model.draftPrompt == "Regular draft")
            #expect(model.chip.draft.isEmpty)
            await model.chooseSavedLocalProvider()
            #expect(model.endpoint == local)
            #expect(model.selectedModel == long8Bit)
            #expect(model.chip.modelID == "Chip-Rehearsal-Alt")
            #expect(model.chip.draft == "Chip draft" && model.draftPrompt == "Regular draft")
        } else {
            #expect(model.endpoint == local)
            #expect(model.selectedModel == long8Bit)
            #expect(model.chip.draft == "Chip draft")
        }
    }

    @MainActor
    @Test func effortLabelsAndMetadataStayModelSpecific() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let model = ChatViewModel(store: SessionStore(directory: directory), autoLoad: false)
        await connect(model, path: "effort")

        #expect(model.selectedModel == long4Bit)
        #expect(model.selectedEffort == "low")
        #expect(ModelPickerText.effort("xhigh") == "Extra high")
        #expect(ModelPickerText.effort("low") == "Low")
        let content = ModelPickerListContent(models: model.models, selectedModel: model.selectedModel)
        #expect(content.options == [long4Bit])
        model.selectEffort("xhigh")
        #expect(model.selectedEffort == "xhigh")
        #expect(ModelPickerText.effort("xhigh") == "Extra high")
    }
}
