# iOS broadcast playback

This is the app-owned broadcast player retained when tgcalls development removed
its broadcast connection mode. The decoder, media context, and audio renderer
come from tgcalls `c1de0882de9013df246252129b95430f48b20eec`.

`GroupBroadcastContext` connects the iOS wrapper's part requests, video sinks,
volumes, and network state to that player. It keeps playback during the
broadcast → None → RTC join sequence and releases it when RTC connects.
Control calls use the wrapper's serial queue; audio rendering uses the ADM's
playout thread; decoder work, requests, cancellation, and destruction use the
tgcalls media thread. `MediaStreaming.mm` also uses the retained player.

Video uses the existing software I420 conversion directly: the removed Darwin
platform decoding setup was a no-op on iOS. Live streams retain the app's custom
group engine selection and render through `GroupInstanceDescriptor.onPlayoutFrame`.

Run the host integration test with
`//submodules/TgVoipWebrtc:group_broadcast_context_test`; it uses the real SFU
MP4 fixture with fake part requests. The renderer's route-format checks live in
`//submodules/TgVoipWebrtc:streaming_audio_renderer_test`.
