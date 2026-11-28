import AppKit
import SwiftUI

/// A fixed centre remains neutral even when an effect permits only the cold
/// half. Clamp before AppKit presents the thumb, including keyboard changes.
struct TemperatureSlider: NSViewRepresentable {
  @Binding var value: Double
  let range: ClosedRange<Double>
  func makeCoordinator() -> Coordinator { Coordinator(self) }
  func makeNSView(context: Context) -> NSSlider {
    let slider = NSSlider(value: value, minValue: -1, maxValue: 1,
      target: context.coordinator, action: #selector(Coordinator.changed(_:)))
    slider.isContinuous = true; slider.numberOfTickMarks = 3
    slider.allowsTickMarkValuesOnly = false; slider.controlSize = .small
    slider.setAccessibilityLabel(L("Temperature"))
    return slider
  }
  func updateNSView(_ slider: NSSlider, context: Context) {
    context.coordinator.parent = self
    slider.doubleValue = min(range.upperBound, max(range.lowerBound, value))
    slider.setAccessibilityValueDescription(SurfaceTemperature.caption(slider.doubleValue))
    slider.toolTip = range.upperBound == 0
      ? "This effect supports neutral through maximum frost. Heat is unavailable."
      : "Frosted · Neutral · Heat mirages"
  }
  final class Coordinator: NSObject {
    var parent: TemperatureSlider
    init(_ parent: TemperatureSlider) { self.parent = parent }
    @objc func changed(_ slider: NSSlider) {
      let value = min(parent.range.upperBound, max(parent.range.lowerBound, slider.doubleValue))
      slider.doubleValue = value; parent.value = value
      slider.setAccessibilityValueDescription(SurfaceTemperature.caption(value))
    }
  }
}
