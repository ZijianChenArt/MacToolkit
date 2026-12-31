import SwiftUI

struct DuoSettings: View {
    @ObservedObject var m: IsletModel
    @ObservedObject var duo: DuoController

    var body: some View {
        let enabled = m.modules.contains(.duo)
        Section {
            Toggle(isOn: m.toggle(.duo)) {
                Text("启用开合动效")
                Text(duo.lidOnly ? "未读到转轴角度，仅在合盖再打开并解锁后播放过渡动画。" : "合盖时，画面从顶部逐渐收窄、变暗和模糊。开盖时恢复清晰。")
            }
            if enabled {
                if !duo.lidOnly {
                    Toggle(isOn: $duo.lockOpening) {
                        Text("锁屏时播放开盖动效")
                        Text("完全合盖后，在锁屏画面上从转轴向上恢复清晰。解锁后不重复播放。")
                    }
                    .disabled(duo.previewing)
                }
                LabeledContent {
                    if !m.canCapture {
                        Button("权限管理…") { m.navigate(.permissions) }
                    } else if duo.previewing {
                        Button("停止预览") { duo.preview() }
                    } else {
                        HStack {
                            Button("预览开盖") { duo.preview(opening: true) }
                            Button("预览开合") { duo.preview() }
                        }
                        .disabled(!duo.hasScreen)
                    }
                } label: {
                    Text("内建显示屏")
                    Text(duo.hasSensor && m.running(.duo) ? "已连接转轴传感器" : m.status(.duo))
                }
            }
        }
        Section {
            LabeledContent {
                HStack {
                    Slider(value: Binding(get: { duo.threshold }, set: { duo.threshold = $0.rounded() }), in: 45...110)
                        .disabled(duo.lidOnly)
                        .accessibilityLabel("起始角度")
                    Text("\(Int(duo.threshold))°").monospacedDigit().frame(width: 42, alignment: .trailing)
                }.frame(maxWidth: 210)
            } label: {
                Text("起始角度")
                Text("屏幕与键盘的夹角小于此值时生效")
            }
            LabeledContent {
                HStack {
                    Slider(value: $duo.blur, in: 0.1...1)
                        .accessibilityLabel("模糊强度")
                    Text("\(Int((duo.blur * 100).rounded()))%").monospacedDigit().frame(width: 42, alignment: .trailing)
                }.frame(maxWidth: 210)
            } label: {
                Text("模糊强度")
                Text("靠近转轴的区域保持清晰")
            }
            HStack {
                Spacer()
                Button("恢复默认值") {
                    duo.threshold = DuoMotion.defaultAngle
                    duo.blur = DuoMotion.defaultBlur
                }
            }
        } footer: {
            Text(duo.lidOnly ? "兼容模式无法跟随转轴角度。预览可查看完整动效。" : "低于起始角度时，停在哪就保留对应的模糊程度，继续开合时从原处接着变化。锁屏期间不采集屏幕。若系统不支持锁屏动效，将在解锁后展开。")
        }
        .disabled(!enabled || duo.previewing)
    }
}
