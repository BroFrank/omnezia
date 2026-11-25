import QtQuick
import QtQuick.Effects
import qs.Commons
import qs.Commons as Commons

// The Omnezia mark: a ring, five inner strokes, and five outward rays.
//
// The SVG ships white and is painted through its alpha with MultiEffect's mask,
// so the glyph follows the theme's foreground wherever the widget draws it — the
// same trick the bar's tray icons use. Colorization would not work here: it keeps
// the source's lightness, so a tinted mark stayed tinted rather than themed.
//
// The asset is a simplified rendition of the supplied artwork. The original
// excalidraw paths collapse into a blob at the bar's 22px slot.
Item {
  id: root

  property real iconSize: Style.font.icon
  property color color: Commons.Color.foreground
  property bool busy: false

  width: iconSize
  height: iconSize
  implicitWidth: iconSize
  implicitHeight: iconSize

  readonly property real renderSize: Math.max(4, root.iconSize)
  readonly property bool pulsing: root.busy && !Style.reduceMotion
  property double pulseOpacity: 1.0

  opacity: root.pulsing ? root.pulseOpacity : 1.0

  Image {
    id: shape
    anchors.fill: parent
    source: Qt.resolvedUrl("assets/omnezia.svg")
    // Two device pixels per logical pixel keeps the strokes crisp at bar size.
    sourceSize.width: root.renderSize * 2
    sourceSize.height: root.renderSize * 2
    fillMode: Image.PreserveAspectFit
    asynchronous: false
    smooth: true
    // Hidden, but kept as a texture so the effect can sample it as a mask.
    visible: false
    layer.enabled: true
  }

  Rectangle {
    anchors.fill: parent
    color: root.color
    layer.enabled: true
    layer.effect: MultiEffect {
      maskEnabled: true
      maskSource: shape
      maskThresholdMin: 0.5
      maskSpreadAtMin: 1.0
    }
  }

  Timer {
    // A slow fade while a start or stop is in flight, so the bar icon does not
    // look like the tunnel simply refused.
    running: root.pulsing
    interval: Style.duration(650)
    repeat: true
    triggeredOnStart: true
    onTriggered: root.pulseOpacity = root.pulseOpacity > 0.7 ? 0.55 : 1.0
  }
}
