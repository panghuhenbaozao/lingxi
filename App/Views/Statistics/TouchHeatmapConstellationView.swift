import SwiftUI

/// 灵犀 8.0 · 26 键「指尖热力星座图」：
/// 使用高分辨率矢量 Canvas 绘制每个按键中心锚点到实际习惯落点的 2D 偏移向量，并支持点按查看单键精度遥测。
struct TouchHeatmapConstellationView: View {
    let profile: TouchCalibrationProfile

    @State private var selectedKey: String?

    private static let rows: [[String]] = [
        ["q", "w", "e", "r", "t", "y", "u", "i", "o", "p"],
        ["a", "s", "d", "f", "g", "h", "j", "k", "l"],
        ["z", "x", "c", "v", "b", "n", "m"]
    ]

    private var insight: TouchDriftInsight {
        TouchDriftInsight.analyze(profile)
    }

    var body: some View {
        let currentInsight = insight
        let activeSelectedKey = selectedKey
        VStack(alignment: .leading, spacing: 10) {
            GeometryReader { geo in
                let canvasSize = geo.size
                Canvas { context, size in
                    drawConstellation(in: &context, size: size, selectedKey: activeSelectedKey)
                }
                .contentShape(Rectangle())
                .onTapGesture { location in
                    selectedKey = hitTestKey(at: location, in: canvasSize)
                }
            }
            .frame(height: 152)
            .opacity(profile.calibrationApplied ? 1.0 : 0.45)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("指尖热力星座图：已校准 \(currentInsight.calibratedKeyCount) 个按键，共采样 \(currentInsight.totalSamples) 次。\(currentInsight.dominantBiasSummary)")

            Text(currentInsight.dominantBiasSummary)
                .font(.caption)
                .foregroundStyle(Color(Design.Palette.charcoal))
                .fixedSize(horizontal: false, vertical: true)

            if let selectedKey {
                selectedKeyInspector(selectedKey)
            } else if !currentInsight.topDriftedKeys.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("偏移最明显的按键（点上方键位可查看详情）")
                        .font(.caption2)
                        .foregroundStyle(Color(Design.Palette.stone))
                    LXFlowLayout(spacing: 6, lineSpacing: 6) {
                        ForEach(currentInsight.topDriftedKeys) { item in
                            Button {
                                selectedKey = item.key
                            } label: {
                                LXTag(
                                    text: String(format: "%@ %@ %.1fpt", item.key.uppercased(), item.arrowSymbol, item.magnitude),
                                    tint: item.magnitude >= 3.5 ? Color(Design.Palette.warning) : Color(Design.Palette.accent),
                                    filled: true
                                )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }

            HStack(spacing: 12) {
                legendDot(color: Color(Design.Palette.stone).opacity(0.45), text: "键帽中心")
                legendDot(color: Color(Design.Palette.accent), text: "轻度补偿")
                legendDot(color: Color(Design.Palette.warning), text: "显著偏移")
                Spacer(minLength: 0)
                Text("星标 = 实际落点")
                    .font(.caption2)
                    .foregroundStyle(Color(Design.Palette.stone))
            }
        }
        .padding(.vertical, 4)
    }

    private func selectedKeyInspector(_ key: String) -> some View {
        let stat = profile.perKey[key]
        let count = stat?.count ?? 0
        let dx = stat?.avgDX ?? 0
        let dy = stat?.avgDY ?? 0
        let mag = hypot(dx, dy)
        let drifted = TouchDriftInsight.DriftedKey(key: key, count: count, avgDX: dx, avgDY: dy, magnitude: mag)

        return HStack(spacing: 10) {
            Text(key.uppercased())
                .font(.subheadline.weight(.bold).monospaced())
                .foregroundStyle(Color(Design.Palette.accent))
                .frame(width: 28, height: 28)
                .background(Color(Design.Palette.accentSoft), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                Text(count >= 5 ? "\(drifted.directionLabel) · 已补偿热区" : (count > 0 ? "学习中（已采样 \(count)/5 次）" : "暂无采样记录"))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Color(Design.Palette.ink))
                if count > 0 {
                    Text(String(format: "采样 %d 次 · ΔX %+.1fpt · ΔY %+.1fpt", count, dx, dy))
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(Color(Design.Palette.stone))
                }
            }
            Spacer(minLength: 4)
            Button {
                selectedKey = nil
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .font(.footnote)
                    .foregroundStyle(Color(Design.Palette.stone))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("关闭单键详情")
        }
        .padding(10)
        .background(Color(Design.Palette.surface), in: RoundedRectangle(cornerRadius: Design.Radius.input, style: .continuous))
    }

    private func legendDot(color: Color, text: String) -> some View {
        HStack(spacing: 4) {
            Circle()
                .fill(color)
                .frame(width: 7, height: 7)
            Text(text)
                .font(.caption2)
                .foregroundStyle(Color(Design.Palette.stone))
        }
    }

    // MARK: - 矢量星座绘制与命中检测

    private func keyRects(in size: CGSize) -> [(key: String, rect: CGRect)] {
        guard size.width > 40, size.height > 40 else { return [] }
        let hGap: CGFloat = 4
        let vGap: CGFloat = 6
        let rowCount = CGFloat(Self.rows.count)
        let keyW = (size.width - hGap * 9) / 10.0
        let keyH = (size.height - vGap * (rowCount - 1)) / rowCount
        var result: [(String, CGRect)] = []
        result.reserveCapacity(26)

        for (rowIdx, row) in Self.rows.enumerated() {
            let rowWidth = CGFloat(row.count) * keyW + CGFloat(row.count - 1) * hGap
            let startX = (size.width - rowWidth) / 2.0
            let y = CGFloat(rowIdx) * (keyH + vGap)
            for (colIdx, key) in row.enumerated() {
                let x = startX + CGFloat(colIdx) * (keyW + hGap)
                result.append((key, CGRect(x: x, y: y, width: keyW, height: keyH)))
            }
        }
        return result
    }

    private func hitTestKey(at point: CGPoint, in size: CGSize) -> String? {
        for item in keyRects(in: size) {
            if item.rect.insetBy(dx: -2, dy: -3).contains(point) {
                return selectedKey == item.key ? nil : item.key
            }
        }
        return nil
    }

    private func drawConstellation(in context: inout GraphicsContext, size: CGSize, selectedKey: String?) {
        let surfaceColor = Color(Design.Palette.surface)
        let accentColor = Color(Design.Palette.accent)
        let accentSoftColor = Color(Design.Palette.accentSoft)
        let warningColor = Color(Design.Palette.warning)
        let hairlineColor = Color(Design.Palette.hairline)
        let inkColor = Color(Design.Palette.ink)
        let stoneColor = Color(Design.Palette.stone)

        for (key, rect) in keyRects(in: size) {
            let stat = profile.perKey[key]
            let count = stat?.count ?? 0
            let dx = stat?.avgDX ?? 0
            let dy = stat?.avgDY ?? 0
            let drift = hypot(dx, dy)
            let isCalibrated = count >= 5
            let isSelected = (selectedKey == key)
            let isHighDrift = drift >= 3.5

            let tilePath = Path(roundedRect: rect, cornerRadius: 7, style: .continuous)
            let fillColor: Color
            if isCalibrated {
                let heatAlpha = min(0.32, 0.12 + drift * 0.032)
                fillColor = (isHighDrift ? warningColor : accentColor).opacity(heatAlpha)
            } else if count > 0 {
                fillColor = accentSoftColor.opacity(0.65)
            } else {
                fillColor = surfaceColor
            }
            context.fill(tilePath, with: .color(fillColor))

            let strokeColor = isSelected
                ? accentColor
                : (isCalibrated ? (isHighDrift ? warningColor.opacity(0.45) : accentColor.opacity(0.35)) : hairlineColor)
            context.stroke(tilePath, with: .color(strokeColor), lineWidth: isSelected ? 1.5 : 0.6)

            // 左上角字母标示（避免被中心落点星标遮挡）
            let labelText = Text(key.uppercased())
                .font(.caption2.weight(isCalibrated || isSelected ? .bold : .medium))
                .foregroundColor(isCalibrated ? inkColor : stoneColor)
            context.draw(labelText, at: CGPoint(x: rect.minX + 3.5, y: rect.minY + 2.5), anchor: .topLeading)

            // 键帽几何中心锚点
            let center = CGPoint(x: rect.midX, y: rect.midY + 4)
            let anchorRect = CGRect(x: center.x - 1.5, y: center.y - 1.5, width: 3, height: 3)
            context.fill(Path(ellipseIn: anchorRect), with: .color(stoneColor.opacity(count > 0 ? 0.45 : 0.22)))

            guard count > 0 else { continue }

            // 将 ±6pt 偏移平滑映射到键帽可视星区（保证绝不越出相邻键造成混乱）
            let maxReachX = max(4.0, rect.width * 0.34)
            let maxReachY = max(4.0, rect.height * 0.28)
            let clampedDX = max(-6.0, min(6.0, dx))
            let clampedDY = max(-6.0, min(6.0, dy))
            let landing = CGPoint(
                x: center.x + CGFloat(clampedDX / 6.0) * maxReachX,
                y: center.y + CGFloat(clampedDY / 6.0) * maxReachY
            )
            let starTint = isCalibrated ? (isHighDrift ? warningColor : accentColor) : accentColor.opacity(0.55)

            // 偏移连线向量
            var vectorPath = Path()
            vectorPath.move(to: center)
            vectorPath.addLine(to: landing)
            context.stroke(
                vectorPath,
                with: .color(starTint.opacity(0.8)),
                style: StrokeStyle(lineWidth: isCalibrated ? 1.4 : 1.0, lineCap: .round)
            )

            // 外晕 + 实心落点星标
            if isCalibrated {
                let haloR: CGFloat = isSelected ? 6.5 : 5.0
                let haloRect = CGRect(x: landing.x - haloR, y: landing.y - haloR, width: haloR * 2, height: haloR * 2)
                context.fill(Path(ellipseIn: haloRect), with: .color(starTint.opacity(0.22)))
            }
            let dotR: CGFloat = isCalibrated ? 2.6 : 1.9
            let dotRect = CGRect(x: landing.x - dotR, y: landing.y - dotR, width: dotR * 2, height: dotR * 2)
            context.fill(Path(ellipseIn: dotRect), with: .color(starTint))
        }
    }
}
