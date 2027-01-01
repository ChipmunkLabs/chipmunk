import SwiftUI

/// A local, accessible histogram of attempts, not an account dashboard or
/// estimated token chart. Counts at exact rolling boundaries are deterministic.
struct UsageActivityTrend: View {
    let activity:UsageActivity
    let week:Bool
    @Environment(\.workspaceTheme) private var theme
    private var maximum:Int { max(1,activity.buckets.map(\.requests).max() ?? 0) }

    private func label(_ bucket:UsageActivity.Bucket, compact:Bool) -> String {
        let count=activity.buckets.count, width=week ? 1 : 4
        let younger=(count-1-bucket.id)*width, older=younger+width
        if compact {return "\(younger)–\(older)\(week ? "d" : "h")"}
        return "\(younger)–\(older) \(week ? "days" : "hours") ago"
    }
    var body:some View {
        VStack(alignment:.leading,spacing:10) {
            HStack {
                Text("Request activity").font(.headline).accessibilityAddTraits(.isHeader)
                Spacer()
                Text(week ? "7 × 24-hour windows" : "6 × 4-hour windows")
                    .font(.caption).foregroundStyle(Color.readableSecondary)
            }
            if activity.buckets.allSatisfy({$0.requests==0}) {
                Text("No recorded attempts in these time windows.")
                    .font(.callout).foregroundStyle(Color.readableSecondary)
                    .frame(maxWidth:.infinity,alignment:.leading).padding(.vertical,12)
            } else {
                HStack(alignment:.bottom,spacing:8) {
                    ForEach(activity.buckets) {bucket in
                        VStack(spacing:4) {
                            Text(bucket.requests.formatted()).font(.caption.weight(.semibold)).monospacedDigit()
                                .lineLimit(1).minimumScaleFactor(0.6)
                            GeometryReader {geo in
                                let done=geo.size.height*CGFloat(bucket.completed)/CGFloat(maximum)
                                let other=geo.size.height*CGFloat(bucket.requests-bucket.completed)/CGFloat(maximum)
                                ZStack(alignment:.bottom) {
                                    RoundedRectangle(cornerRadius:4).fill(Color.primary.opacity(0.035))
                                    VStack(spacing:0) {
                                        Rectangle().fill(Color.secondary.opacity(0.50)).frame(height:other)
                                        Rectangle().fill(theme.color).frame(height:done)
                                    }.clipShape(RoundedRectangle(cornerRadius:4))
                                }
                            }.frame(height:70)
                            Text(label(bucket,compact:true)).font(.caption2).foregroundStyle(Color.readableSecondary)
                                .lineLimit(1).minimumScaleFactor(0.70)
                        }
                        .frame(maxWidth:.infinity)
                        .accessibilityElement(children:.ignore)
                        .accessibilityLabel(label(bucket,compact:false))
                        .accessibilityValue("\(bucket.requests) attempts, \(bucket.completed) completed")
                        .help("\(label(bucket,compact:false)): \(bucket.requests) attempts · \(bucket.completed) completed")
                    }
                }
                HStack(spacing:12) {
                    Label("Completed",systemImage:"square.fill").foregroundStyle(theme.color)
                    HStack(spacing:4){Rectangle().fill(Color.secondary.opacity(0.50)).frame(width:9,height:9);Text("Other attempts").foregroundStyle(Color.readableSecondary)}
                    Spacer()
                }.font(.caption)
            }
            if activity.futureRequests>0 {
                Label("\(activity.futureRequests.formatted()) future-dated attempt(s) are counted separately because the system clock differs.",systemImage:"clock.badge.exclamationmark")
                    .font(.caption).foregroundStyle(Color.warmAccent).fixedSize(horizontal:false,vertical:true)
            }
            Text("Each started attempt counts once, including failures and cancellations. This is recorded library activity, not provider account usage.")
                .font(.caption).foregroundStyle(Color.readableSecondary).fixedSize(horizontal:false,vertical:true)
        }.padding(14).frame(maxWidth:.infinity,alignment:.leading)
            .background(Color.primary.opacity(0.035),in:RoundedRectangle(cornerRadius:12))
            .accessibilityIdentifier("usage-activity-trend")
    }
}
