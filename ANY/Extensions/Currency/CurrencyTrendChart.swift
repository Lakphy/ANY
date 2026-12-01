import Charts
import SwiftUI

/// Recent movement of one pair. The rate, picker and source line stay elsewhere on the card.
struct CurrencyTrendChart: View {
    let pair: String
    let points: [RateSeriesPoint]

    private static let gridColor = Color.primary.opacity(0.08)
    private static let labelColor = Color.primary.opacity(0.4)

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.s) {
            Text(verbatim: "\(pair) · 近 24 小时")
                .font(Theme.Typography.caption)
                .foregroundStyle(.secondary)

            Chart {
                ForEach(points) { point in
                    LineMark(
                        x: .value("时间", point.collectedAt),
                        y: .value("汇率", point.rateDouble),
                        series: .value("区间", point.segment)
                    )
                    .foregroundStyle(Color.primary)
                    .lineStyle(StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
                    .interpolationMethod(.linear)
                    if point.isolated {
                        PointMark(
                            x: .value("时间", point.collectedAt),
                            y: .value("汇率", point.rateDouble)
                        )
                        .foregroundStyle(Color.primary)
                        .symbolSize(40)
                    }
                }
            }
            .chartXScale(domain: RateHistory.xDomain(for: points))
            .chartYScale(domain: RateHistory.yDomain(for: points))
            .chartLegend(.hidden)
            .chartPlotStyle { $0.clipped() }
            .chartXAxis {
                AxisMarks(values: .automatic(desiredCount: 4)) { value in
                    AxisGridLine().foregroundStyle(Self.gridColor)
                    AxisValueLabel {
                        if let date = value.as(Date.self) {
                            Text(date.formatted(.dateTime.month(.twoDigits).day(.twoDigits).hour(.twoDigits(amPM: .omitted))))
                                .font(Theme.Typography.micro.monospacedDigit())
                                .foregroundStyle(Self.labelColor)
                        }
                    }
                }
            }
            .chartYAxis {
                AxisMarks(values: .automatic(desiredCount: 3)) { value in
                    AxisGridLine().foregroundStyle(Self.gridColor)
                    AxisValueLabel {
                        if let number = value.as(Double.self) {
                            Text(number.formatted(.number.precision(.significantDigits(4...4))))
                                .font(Theme.Typography.micro.monospacedDigit())
                                .foregroundStyle(Self.labelColor)
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity)
            .frame(height: 120)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(pair) 近 24 小时走势")
    }
}
