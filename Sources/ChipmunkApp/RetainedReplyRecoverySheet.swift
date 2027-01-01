import AppKit
import SwiftUI

/// An explicitly opened local view of the exact retained in-memory reply.
/// Copying/artifact creation does not attach it to a chat or send it anywhere.
struct RetainedReplyRecoverySheet: View {
    @ObservedObject var model:ChatViewModel
    let preview:RetainedReplyPreview
    @Environment(\.dismiss) private var dismiss
    @State private var confirming=false
    @State private var busy=false
    @State private var message:String?
    private var current:Bool { model.retainedReplyIsCurrent(preview) }

    var body:some View {
        VStack(alignment:.leading,spacing:12) {
            SheetHeading(icon:"clock.arrow.circlepath",title:"Retained reply",
                detail:"A private recovery copy, not a newly generated or saved chat reply.")
            Label(preview.parentMatches ? "The exact saved prompt matched at this review." : "Saved conversation changed; this text is not attached to a newer prompt.",
                  systemImage:preview.parentMatches ? "checkmark.shield" : "exclamationmark.shield")
                .font(.callout).foregroundStyle(preview.parentMatches ? Color.readableSecondary : Color.warmAccent)
                .fixedSize(horizontal:false,vertical:true)
            HStack {
                Text("\(preview.byteCount.formatted()) UTF-8 bytes · \(preview.state.rawValue)")
                    .font(.caption).foregroundStyle(Color.readableSecondary)
                Spacer()
                if preview.byteCount>64*1024 {Text("Preview limited; full copy available").font(.caption).foregroundStyle(.secondary)}
            }
            ScrollView {
                Text(verbatim:preview.displayText).font(.callout).textSelection(.enabled)
                    .frame(maxWidth:.infinity,alignment:.leading).padding(12)
            }.frame(minHeight:180,maxHeight:280)
                .background(Color.primary.opacity(0.045),in:RoundedRectangle(cornerRadius:8))
            Text("Copy or save this text separately before removing the memory retry link. Saved chats and any retained recovery checkpoint are not deleted.")
                .font(.caption).foregroundStyle(Color.readableSecondary).fixedSize(horizontal:false,vertical:true)
            if !current {Text("The selected retained reply changed. Close and open a fresh review.").font(.callout).foregroundStyle(Color.warmAccent)}
            if let message {Text(message).font(.callout).textSelection(.enabled)}
            HStack(spacing:9) {
                Button("Copy full text"){ copy() }.buttonStyle(ActionStyle(.secondary)).disabled(!current || busy)
                Button("Save separate artifact"){ save() }.buttonStyle(ActionStyle(.secondary))
                    .disabled(!current || busy || preview.byteCount>ArtifactLibrary.sizeLimit)
                Spacer()
                Button("Close"){ dismiss() }.keyboardShortcut(.cancelAction).buttonStyle(ActionStyle(.quiet)).disabled(busy)
            }
            HStack {
                if busy {ProgressView().controlSize(.small)}
                Spacer()
                Button("Remove pending retry…",role:.destructive){confirming=true}
                    .buttonStyle(ActionStyle(.danger,compact:true)).disabled(!current || busy)
            }
        }
        .padding(22).frame(width:610)
        .interactiveDismissDisabled(busy)
        .confirmationDialog("Stop retrying this retained reply?",isPresented:$confirming,titleVisibility:.visible) {
            Button("Remove memory retry link",role:.destructive){detach()}
            Button("Cancel",role:.cancel){}
        } message:{
            Text("This stops automatic retries of this in-memory copy. It does not delete a saved message or a retained streaming checkpoint. Copy or save the text separately first if you need it.")
        }
    }
    private func copy() {
        guard current else{return}
        NSPasteboard.general.clearContents()
        if NSPasteboard.general.setString(preview.text,forType:.string) {message="Copied the full retained text."}
        else{message="Could not copy the retained text."}
    }
    private func save() {
        do {try model.saveRetainedReplyAsArtifact(preview);message="Saved a separate local artifact. The reply remains retained until you remove its pending link."}
        catch{message=error.localizedDescription}
    }
    private func detach() {
        guard current,!busy else{return};busy=true
        Task {
            defer{busy=false}
            do{try await model.detachRetainedReply(preview);dismiss()}
            catch{message=error.localizedDescription}
        }
    }
}
