import SwiftUI

public enum SoundbrennerAppStyle {
  public static let tint = Color.teal
  public static let metricTitle = Font.subheadline.weight(.semibold)
  public static let metricValue = Font.largeTitle.bold()
  public static let metricChange = Font.headline
  public static let rowValue = Font.body
  public static let rowDate = Font.subheadline
}

public struct SoundbrennerDashboardSectionMargins: ViewModifier {
  private let top: CGFloat

  public init(top: CGFloat) {
    self.top = top
  }

  public func body(content: Content) -> some View {
    #if os(iOS)
    if #available(iOS 26.0, *) {
      content.listSectionMargins(.top, top).listSectionMargins(.bottom, 0)
    } else {
      content
    }
    #else
    content
    #endif
  }
}

public struct SoundbrennerMetricRow: View {
  private let title: String
  private let value: String
  private let changeText: String?
  private let changeColor: Color
  private let emptyValue: String?

  public init(
    title: String,
    value: String?,
    changeText: String? = nil,
    changeColor: Color = .secondary,
    emptyValue: String? = nil
  ) {
    self.title = title
    self.value = value ?? emptyValue ?? "No data"
    self.changeText = changeText
    self.changeColor = changeColor
    self.emptyValue = value == nil ? emptyValue : nil
  }

  public var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      Text(title)
        .font(SoundbrennerAppStyle.metricTitle)
        .foregroundStyle(SoundbrennerAppStyle.tint)

      HStack(alignment: .firstTextBaseline, spacing: 5) {
        Text(value)
          .font(emptyValue == nil ? SoundbrennerAppStyle.metricValue : .title2)
          .foregroundStyle(emptyValue == nil ? Color.primary : Color.secondary)
          .monospacedDigit()
          .lineLimit(1)
          .minimumScaleFactor(0.72)

        if let changeText {
          Text(changeText)
            .font(SoundbrennerAppStyle.metricChange)
            .foregroundStyle(changeColor)
            .monospacedDigit()
            .lineLimit(1)
            .layoutPriority(1)
        }
      }
    }
    .listRowInsets(EdgeInsets(top: 16, leading: 16, bottom: 12, trailing: 16))
    .accessibilityElement(children: .combine)
  }
}

public struct SoundbrennerHistoryRow: View {
  private let value: String
  private let date: String

  public init(value: String, date: String) {
    self.value = value
    self.date = date
  }

  public var body: some View {
    VStack(alignment: .leading, spacing: 2) {
      Text(value)
        .font(SoundbrennerAppStyle.rowValue)
        .monospacedDigit()
        .foregroundStyle(.primary)
      Text(date)
        .font(SoundbrennerAppStyle.rowDate)
        .foregroundStyle(.secondary)
    }
    .padding(.vertical, 4)
    .accessibilityElement(children: .combine)
  }
}

public struct SoundbrennerWidgetMetricBlock: View {
  private let value: String
  private let label: String
  private let change: String?
  private let changeColor: Color

  public init(value: String, label: String, change: String? = nil, changeColor: Color = .secondary) {
    self.value = value
    self.label = label
    self.change = change
    self.changeColor = changeColor
  }

  public var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      HStack(alignment: .center, spacing: 5) {
        Text(value)
          .font(.system(size: 17, weight: .bold))
          .foregroundStyle(.primary)
          .monospacedDigit()
          .lineLimit(1)
          .minimumScaleFactor(0.8)

        if let change {
          Text(change)
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(changeColor)
            .monospacedDigit()
            .lineLimit(1)
            .layoutPriority(1)
        }
      }

      Text(label)
        .font(.system(size: 13, weight: .regular))
        .foregroundStyle(.primary)
        .lineLimit(1)
        .minimumScaleFactor(0.8)
    }
  }
}
