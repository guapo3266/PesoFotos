import AVKit
import SwiftUI

struct LocalVideoPlayerView: View {
    let player: AVPlayer

    var body: some View {
        VideoPlayer(player: player)
            .ignoresSafeArea(edges: .horizontal)
            .onAppear {
                player.play()
            }
            .onDisappear {
                player.pause()
            }
    }
}
