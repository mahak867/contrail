import SwiftUI
import Accessibility

/// Hands a `ChartAudio` to VoiceOver as an Audio Graph: the person picks "Audio Graph" in the rotor (or "Chart
/// details") to hear the bars as rising and falling tones and to move through them point by point.
struct ChartAudioDescriptor: AXChartDescriptorRepresentable {
    var chart: ChartAudio

    func makeChartDescriptor() -> AXChartDescriptor {
        let unit = chart.unit
        let xAxis = AXCategoricalDataAxisDescriptor(title: chart.xTitle, categoryOrder: chart.categories)
        let yAxis = AXNumericDataAxisDescriptor(title: chart.yTitle, range: chart.yRange, gridlinePositions: []) { value in
            ChartAudio.spoken(value, unit: unit)
        }
        let series = chart.series.map { s in
            AXDataSeriesDescriptor(name: s.name, isContinuous: false, dataPoints: s.points.map { p in
                AXDataPoint(x: p.x, y: p.y, additionalValues: [], label: p.label)
            })
        }
        return AXChartDescriptor(title: chart.title, summary: chart.summary, xAxis: xAxis, yAxis: yAxis,
                                 additionalAxes: [], series: series)
    }
}

extension View {
    /// Makes a hand-drawn chart one VoiceOver element: its title, a summary as the value, and an Audio Graph
    /// with every bar. The summary and every bar are read as the value, so nothing is lost by merging the bars.
    func chartAudio(_ chart: ChartAudio, label: String? = nil) -> some View {
        accessibilityElement(children: .ignore)
            .accessibilityLabel(label ?? String(localized: "\(chart.title) chart"))
            .accessibilityValue(chart.spokenValue)
            .accessibilityChartDescriptor(ChartAudioDescriptor(chart: chart))
    }

    /// Marks this view as a stop for a rotor in `namespace`; no-op when there is none (the view used on its own).
    @ViewBuilder
    func rotorEntry<ID: Hashable>(_ id: ID, in namespace: Namespace.ID?) -> some View {
        if let namespace {
            accessibilityRotorEntry(id: id, in: namespace)
        } else {
            self
        }
    }
}
