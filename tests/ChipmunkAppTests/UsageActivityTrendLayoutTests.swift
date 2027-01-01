import AppKit
import SwiftUI
import Testing
@testable import ChipmunkApp

@Suite(.serialized)
struct UsageActivityTrendLayoutTests {
    @MainActor
    @Test(.enabled(if:ProcessInfo.processInfo.environment["CHIPMUNK_POLISH_RENDER"]=="1"))
    func actualTrendRendersAtCompactAndWideSizesInLightAndDark() throws {
        let now=Date(timeIntervalSince1970:1_800_000_000)
        let input:[UsageRecord]=(0..<18).map{index in
            var row=UsageRecord(route:.local,started:now.addingTimeInterval(-Double(index%6)*4*3600-Double(index/6+1)*60))
            row.outcome=index%3==0 ? .failed : .completed
            return row
        }
        let activity=UsageActivity(input,now:now,step:4*3600,count:6)
        #expect(activity.counted==18 && activity.completed==12)
        let dir=URL(fileURLWithPath:FileManager.default.currentDirectoryPath).appendingPathComponent(".build/out/workspace-review")
        try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true)
        _=NSApplication.shared
        for (label,scheme,appearance) in [("light",ColorScheme.light,NSAppearance.Name.aqua),("dark",ColorScheme.dark,NSAppearance.Name.darkAqua)] {
            for width in [320.0,620.0] {
                let size=NSSize(width:width,height:224)
                let view=UsageActivityTrend(activity:activity,week:false).padding(8)
                    .frame(width:width,height:224)
                    .background(Color(nsColor:.windowBackgroundColor)).environment(\.colorScheme,scheme)
                let host=NSHostingView(rootView:view);host.frame=NSRect(origin:.zero,size:size)
                let window=NSWindow(contentRect:NSRect(origin:NSPoint(x:-12000,y:-12000),size:size),styleMask:[.borderless],backing:.buffered,defer:false)
                window.isReleasedWhenClosed=false;window.appearance=NSAppearance(named:appearance);window.contentView=host
                defer{window.close()}
                host.layoutSubtreeIfNeeded();window.displayIfNeeded()
                let bitmap=try #require(host.bitmapImageRepForCachingDisplay(in:host.bounds))
                host.cacheDisplay(in:host.bounds,to:bitmap)
                let png=try #require(bitmap.representation(using:.png,properties:[:]))
                #expect(png.count>5_000)
                #expect(host.fittingSize.width<=size.width+1 && host.fittingSize.height<=size.height+1)
                try png.write(to:dir.appendingPathComponent("usage-activity-\(Int(width))-\(label).png"))
            }
        }
    }
}
