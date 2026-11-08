#include "Sources/BroadcastPlayback/GroupBroadcastContext.h"
#include "api/video/video_frame.h"
#include "api/video/video_sink_interface.h"
#include "rtc_base/thread.h"

#include <atomic>
#include <chrono>
#include <cstdio>
#include <cstdlib>
#include <fstream>
#include <iterator>
#include <thread>
#include <unistd.h>

namespace {
int failures = 0;
#define CHECK_TRUE(value) do { if (!(value)) { \
    std::printf("FAIL %s:%d: %s\n", __FILE__, __LINE__, #value); ++failures; \
} } while (0)

class Task final : public tgcalls::BroadcastPartTask {
public:
    explicit Task(std::shared_ptr<std::atomic<int>> cancellations) : _cancellations(cancellations) {}
    void cancel() override { ++*_cancellations; }
private:
    std::shared_ptr<std::atomic<int>> _cancellations;
};

class VideoSink final : public rtc::VideoSinkInterface<webrtc::VideoFrame> {
public:
    void OnFrame(const webrtc::VideoFrame &frame) override {
        if (frame.width() > 0 && frame.height() > 0) { ++frames; }
    }
    std::atomic<int> frames{0};
};

template <typename Predicate> bool waitUntil(Predicate predicate) {
    auto deadline = std::chrono::steady_clock::now() + std::chrono::seconds(4);
    do {
        if (predicate()) { return true; }
        std::this_thread::sleep_for(std::chrono::milliseconds(10));
    } while (std::chrono::steady_clock::now() < deadline);
    return false;
}

void appendInt(std::vector<uint8_t> &data, uint32_t value) {
    for (int i = 0; i < 4; ++i) { data.push_back((value >> (i * 8)) & 255); }
}

void appendString(std::vector<uint8_t> &data, const std::string &value) {
    data.push_back(value.size());
    data.insert(data.end(), value.begin(), value.end());
    while (data.size() % 4 != 0) { data.push_back(0); }
}

std::vector<uint8_t> loadPart(const char *path) {
    std::ifstream file(path, std::ios::binary);
    std::vector<uint8_t> mp4((std::istreambuf_iterator<char>(file)), {});
    CHECK_TRUE(!mp4.empty());
    // Telegram's TL broadcast envelope, followed by a real H.264/AAC fixture.
    std::vector<uint8_t> result;
    appendInt(result, 0xa12e810d);
    appendString(result, "mp4");
    appendInt(result, 1); // active channel mask
    appendInt(result, 1); // event count
    appendInt(result, 0); // MP4 starts at payload offset 0
    appendString(result, "unified");
    appendInt(result, 0); // rotation
    appendInt(result, 0); // extra
    result.insert(result.end(), mp4.begin(), mp4.end());
    return result;
}

void testPlaybackAndHandoff(const std::vector<uint8_t> &payload) {
    auto threads = tgcalls::StaticThreads::getThreads();
    auto cancellations = std::make_shared<std::atomic<int>>(0);
    auto videoRequests = std::make_shared<std::atomic<int>>(0);
    auto audioRequests = std::make_shared<std::atomic<int>>(0);
    auto validRequests = std::make_shared<std::atomic<bool>>(true);
    tgcalls::StreamingMediaContext::StreamingMediaContextArguments arguments;
    arguments.threads = threads;
    arguments.requestCurrentTime = [cancellations](auto completion) {
        completion(10000);
        return std::make_shared<Task>(cancellations);
    };
    arguments.requestAudioBroadcastPart = [audioRequests, cancellations](auto, auto, auto) {
        ++*audioRequests;
        return std::make_shared<Task>(cancellations);
    };
    arguments.requestVideoBroadcastPart = [=](int64_t timestamp, int64_t duration, int32_t channel,
            tgcalls::VideoChannelDescription::Quality quality, auto completion) {
        ++*videoRequests;
        if (timestamp < 8000 || duration != 1000 || channel != 1 ||
                quality != tgcalls::VideoChannelDescription::Quality::Full) {
            *validRequests = false;
        }
        tgcalls::BroadcastPart part;
        part.timestampMilliseconds = timestamp;
        part.status = tgcalls::BroadcastPart::Status::Success;
        part.data = payload;
        completion(std::move(part));
        return std::make_shared<Task>(cancellations);
    };
    tgcalls::GroupBroadcastContext context(std::move(arguments));
    auto sink = std::make_shared<VideoSink>();
    context.addVideoSink("unified", sink); // registration before starting must survive
    context.setMode(tgcalls::GroupBroadcastContext::Mode::Broadcast, false, true);
    CHECK_TRUE(context.isConnected() && context.isBroadcast());
    auto hearsAudio = [&] {
        std::vector<int16_t> samples(441 * 2, 0);
        context.render(samples.data(), 441, 2, 44100);
        return std::any_of(samples.begin(), samples.end(), [](int16_t v) { return std::abs(int(v)) > 32; });
    };
    CHECK_TRUE(waitUntil(hearsAudio)); // real demux, decode, ring buffer, and A2DP resampling
    CHECK_TRUE(waitUntil([&] { return sink->frames.load() > 0; }));
    CHECK_TRUE(*videoRequests > 0 && *audioRequests == 0 && *validRequests);

    context.setMode(tgcalls::GroupBroadcastContext::Mode::None, true, true);
    CHECK_TRUE(context.isConnected() && context.isTransitioningToRtc() && !context.isBroadcast());
    CHECK_TRUE(waitUntil(hearsAudio));
    context.setMode(tgcalls::GroupBroadcastContext::Mode::Rtc, true, true);
    context.updateRtcConnected(false);
    CHECK_TRUE(context.isTransitioningToRtc());
    CHECK_TRUE(waitUntil(hearsAudio));
    context.updateRtcConnected(true);
    CHECK_TRUE(context.isConnected() && !context.isTransitioningToRtc());
    std::vector<int16_t> rtcAudio(441 * 2, 1234);
    context.render(rtcAudio.data(), 441, 2, 44100);
    CHECK_TRUE(std::all_of(rtcAudio.begin(), rtcAudio.end(), [](int16_t v) { return v == 1234; }));
    threads->getMediaThread()->BlockingCall([] {});
    int requestsAfterHandoff = videoRequests->load();
    std::this_thread::sleep_for(std::chrono::milliseconds(50));
    threads->getMediaThread()->BlockingCall([] {});
    CHECK_TRUE(*videoRequests == requestsAfterHandoff);
    context.stop();
    context.updateRtcConnected(true); // a late callback must not revive stopped state
    CHECK_TRUE(!context.isConnected() && !context.isBroadcast());
}

void testSeparateAudioRequestsAreCancelled() {
    auto threads = tgcalls::StaticThreads::getThreads();
    auto cancellations = std::make_shared<std::atomic<int>>(0);
    auto audioRequests = std::make_shared<std::atomic<int>>(0);
    auto videoRequests = std::make_shared<std::atomic<int>>(0);
    tgcalls::StreamingMediaContext::StreamingMediaContextArguments arguments;
    arguments.threads = threads;
    arguments.requestCurrentTime = [=](auto completion) {
        completion(10000);
        return std::make_shared<Task>(cancellations);
    };
    arguments.requestAudioBroadcastPart = [=](auto, auto, auto) {
        ++*audioRequests;
        return std::make_shared<Task>(cancellations); // deliberately remains in flight
    };
    arguments.requestVideoBroadcastPart = [=](auto, auto, auto, auto, auto) {
        ++*videoRequests;
        return std::make_shared<Task>(cancellations);
    };
    tgcalls::GroupBroadcastContext context(std::move(arguments));
    context.setMode(tgcalls::GroupBroadcastContext::Mode::Broadcast, false, false);
    CHECK_TRUE(waitUntil([&] { return audioRequests->load() > 0; }));
    context.setMode(tgcalls::GroupBroadcastContext::Mode::None, false, false);
    threads->getMediaThread()->BlockingCall([] {});
    CHECK_TRUE(!context.isConnected());
    CHECK_TRUE(*videoRequests == 0);
    CHECK_TRUE(*cancellations == *audioRequests);
}
} // namespace

int main(int argc, char **argv) {
    if (argc != 2) { return 2; }
    testPlaybackAndHandoff(loadPart(argv[1]));
    testSeparateAudioRequestsAreCancelled();
    tgcalls::StaticThreads::getThreads()->getMediaThread()->BlockingCall([] {});
    std::printf("%s (%d failures)\n", failures == 0 ? "ok" : "failed", failures);
    std::fflush(stdout);
    // Static thread-pool teardown races fire-and-forget cleanup (same as tgcalls_cli).
    _exit(failures == 0 ? 0 : 1);
}
