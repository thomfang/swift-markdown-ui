import SwiftUI

@available(iOS 16.0, macOS 13.0, tvOS 16.0, watchOS 9.0, *)
struct TableView: View {
  @Environment(\.theme.table) private var table
  // 多块窗口里表格可能不在窗口起点:叠加 BlockListView 传下的块起始偏移,cell 偏移才落在整段坐标。
  @Environment(\.markdownTypewriterLeafOffset) private var baseLeafOffset

  private let columnAlignments: [RawTableColumnAlignment]
  private let rows: [RawTableRow]

  // 打字机各 cell 偏移:同步 + 按 rows 记忆化(引用型 memo 存于 @State,body 内可安全读/写)。
  // 只有 rows 变化(内容首现/流式增长)才跑一次 cmark renderPlainText + cellOffsets,其余帧命中记忆化直接返回;
  // 绝不挂在 revealed 上,故流式 tail 关了 EquatableView、body 随 TimelineView 逐帧重评时也不会逐帧重算。
  // ★为何同步而非早先的 .task 异步回填:异步存在「offset 尚未算好」的空缓存帧,该帧所有 cell 落到隐藏分支
  //   → 整表文字瞬时清空、再逐格重打(视觉闪烁),且此额外的异步 @State 回填还会多触发一次布局重排。
  //   同步计算保证首帧即有正确 offset:table 结构/行高稳定,只有 cell 内文字逐字淡入,无清空闪。
  @State private var offsetMemo = TableOffsetMemo()

  init(columnAlignments: [RawTableColumnAlignment], rows: [RawTableRow]) {
    self.columnAlignments = columnAlignments
    self.rows = rows
  }

  var body: some View {
    self.table.makeBody(
      configuration: .init(
        label: .init(self.label),
        content: .init(block: .table(columnAlignments: self.columnAlignments, rows: self.rows))
      )
    )
  }

  private var label: some View {
    Cells(columnAlignments: columnAlignments, rows: rows, offsets: resolvedOffsets(), baseLeafOffset: baseLeafOffset)
  }

  /// Resolve layout inputs below the theme's table container, including frozen Markdown labels.
  private struct Cells: View {
    @Environment(\.tableBorderStyle.strokeStyle.lineWidth) private var borderWidth
    @Environment(\.tableLayoutSizing) private var sizing
    let columnAlignments: [RawTableColumnAlignment]
    let rows: [RawTableRow]
    let offsets: [[Int]]
    let baseLeafOffset: Int

    var body: some View {
      Group {
        if let sizing {
          FittedTableLayout(columns: columnAlignments.count, spacing: borderWidth, sizing: sizing) {
            ForEach(rows.indices, id: \.self) { row in
              ForEach(columnAlignments.indices, id: \.self) { column in
                cell(row: row, column: column)
              }
            }
          }
        } else {
          Grid(horizontalSpacing: borderWidth, verticalSpacing: borderWidth) {
            ForEach(rows.indices, id: \.self) { row in
              GridRow {
                ForEach(columnAlignments.indices, id: \.self) { column in
                  cell(row: row, column: column)
                    .gridColumnAlignment(.init(columnAlignments[column]))
                }
              }
            }
          }
        }
      }
      .padding(borderWidth)
      .tableDecoration(rowCount: rows.count, columnCount: columnAlignments.count,
                       background: TableBackgroundView.init, overlay: TableBorderView.init)
    }

    private func cell(row: Int, column: Int) -> some View {
      TableCell(row: row, column: column, cell: rows[row].cells[column],
                alignment: .init(columnAlignments[column]))
        .markdownTypewriterLeafOffset(baseLeafOffset + TableView.offsetValue(offsets, row: row, column: column))
    }
  }

  /// 同步返回当前 rows 对应的 cell 偏移;仅在 rows 变化时重算(记忆化)。
  /// 这里改写的是引用型 memo 的属性(并非重置 @State 包装本身),不触发视图失效 → 无重渲染回环。
  private func resolvedOffsets() -> [[Int]] {
    if self.offsetMemo.rows != self.rows {
      self.offsetMemo.rows = self.rows
      self.offsetMemo.offsets = self.cellOffsets(in: self.tablePlainText)
    }
    return self.offsetMemo.offsets
  }

  private var rowCount: Int {
    self.rows.count
  }

  private var columnCount: Int {
    self.columnAlignments.count
  }

  /// 整表的 plaintext(与 app 侧 revealed = tail.renderPlainText().count 同源)。
  /// renderPlainText() 定义在 `[BlockNode]` 上,故包成单元素数组。
  private var tablePlainText: String {
    [BlockNode.table(columnAlignments: self.columnAlignments, rows: self.rows)].renderPlainText()
  }

  /// 每个 cell 文本在整表 plaintext 中按行优先顺序定位到的起始字符索引。
  /// 用游标顺序搜索:空 cell / 未命中回退到当前游标(不前进),保证单调不倒退。
  private func cellOffsets(in plainText: String) -> [[Int]] {
    var result: [[Int]] = []
    var searchStart = plainText.startIndex
    var cursorOffset = 0
    for row in 0..<self.rowCount {
      var rowOffsets: [Int] = []
      let cells = self.rows[row].cells
      for column in 0..<self.columnCount {
        let cellText = column < cells.count ? cells[column].content.renderPlainText() : ""
        if cellText.isEmpty {
          rowOffsets.append(cursorOffset)
          continue
        }
        if let range = plainText.range(of: cellText, range: searchStart..<plainText.endIndex) {
          let start = plainText.distance(from: plainText.startIndex, to: range.lowerBound)
          rowOffsets.append(start)
          searchStart = range.upperBound
          cursorOffset = plainText.distance(from: plainText.startIndex, to: range.upperBound)
        } else {
          rowOffsets.append(cursorOffset)
        }
      }
      result.append(rowOffsets)
    }
    return result
  }

  /// 同步记忆化下 offsets 必然覆盖当前 rows;越界仅作防御(理论不达)。
  /// 越界回退为「已完全揭示」偏移(极小值 → InlineText 里 local = revealed - offset 恒为大正数 → 全显),
  /// 而非早先的隐藏哨兵——绝不让某 cell 因取不到 offset 而清空。
  private static let fullyRevealedOffset = Int.min / 2

  private static func offsetValue(_ offsets: [[Int]], row: Int, column: Int) -> Int {
    guard row < offsets.count, column < offsets[row].count else { return fullyRevealedOffset }
    return offsets[row][column]
  }
}

/// One measurement plan per layout invalidation; placement reuses widths and heights.
@available(iOS 16.0, macOS 13.0, tvOS 16.0, watchOS 9.0, *)
private struct FittedTableLayout: Layout {
  var columns: Int
  var spacing: CGFloat
  var sizing: TableLayoutSizing

  struct Plan {
    var widths: [CGFloat]
    var heights: [CGFloat]
    var rows: [CGFloat]
    var size: CGSize
  }
  struct Cache { var plan: Plan? }

  func makeCache(subviews: Subviews) -> Cache { Cache() }

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) -> CGSize {
    measure(subviews, cache: &cache).size
  }

  func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) {
    let plan = measure(subviews, cache: &cache)
    var y = bounds.minY
    for row in plan.rows.indices {
      var x = bounds.minX
      for column in 0..<columns {
        let index = row * columns + column
        subviews[index].place(at: CGPoint(x: x, y: y + (plan.rows[row] - plan.heights[index]) / 2),
                              anchor: .topLeading,
                              proposal: ProposedViewSize(width: plan.widths[column], height: nil))
        x += plan.widths[column] + spacing
      }
      y += plan.rows[row] + spacing
    }
  }

  private func measure(_ subviews: Subviews, cache: inout Cache) -> Plan {
    if let plan = cache.plan { return plan }
    // Empty layouts can occur while SwiftUI inserts/removes the table's cells.
    if subviews.isEmpty { return Plan(widths: [], heights: [], rows: [], size: .zero) }
    var ideal = Array(repeating: CGFloat.zero, count: columns)
    for index in subviews.indices {
      ideal[index % columns] = max(ideal[index % columns], subviews[index].sizeThatFits(.unspecified).width)
    }
    let available = max(0, sizing.width - CGFloat(columns + 1) * spacing)
    let minimum = ideal.map { min($0, sizing.minimum) }
    let preferred = ideal.map { min($0, sizing.preferred) }
    var widths = preferred
    if minimum.reduce(0, +) <= available {
      let extra = available - minimum.reduce(0, +)
      let demand = zip(preferred, minimum).map { $0 - $1 }
      let totalDemand = demand.reduce(0, +)
      if extra < totalDemand {
        widths = zip(minimum, demand).map { $0 + extra * $1 / totalDemand }
      } else {
        let growing = ideal.indices.filter { ideal[$0] > minimum[$0] }
        let recipients = growing.isEmpty ? Array(ideal.indices) : growing
        for column in recipients {
          widths[column] += (extra - totalDemand) / CGFloat(recipients.count)
        }
      }
    }
    var rows = Array(repeating: CGFloat.zero, count: subviews.count / columns)
    var heights: [CGFloat] = []
    heights.reserveCapacity(subviews.count)
    for index in subviews.indices {
      let height = subviews[index].sizeThatFits(ProposedViewSize(width: widths[index % columns], height: nil)).height
      heights.append(height)
      rows[index / columns] = max(rows[index / columns], height)
    }
    let plan = Plan(widths: widths, heights: heights, rows: rows,
                    size: CGSize(width: widths.reduce(0, +) + CGFloat(columns - 1) * spacing,
                                 height: rows.reduce(0, +) + CGFloat(rows.count - 1) * spacing))
    cache.plan = plan
    return plan
  }
}

/// TableView 打字机 offset 的记忆化缓存(引用型:允许在 body 内按 rows 变化同步重算而不触发视图失效)。
private final class TableOffsetMemo {
  var rows: [RawTableRow]?
  var offsets: [[Int]] = []
}

extension HorizontalAlignment {
  fileprivate init(_ rawTableColumnAlignment: RawTableColumnAlignment) {
    switch rawTableColumnAlignment {
    case .none, .left:
      self = .leading
    case .center:
      self = .center
    case .right:
      self = .trailing
    }
  }
}
