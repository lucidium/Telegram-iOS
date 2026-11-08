#pragma once

#include "StreamingMediaContext.h"
#include "StreamingAudioRenderer.h"
#include <algorithm>
#include <map>
#include <mutex>

namespace tgcalls {

// The iOS call wrapper owns playback now that GroupInstanceInterface is RTC-only.
// Control methods run on its serial queue; render() runs on the audio device thread.
class GroupBroadcastContext {
public:
    enum class Mode { None, Rtc, Broadcast };

    explicit GroupBroadcastContext(StreamingMediaContext::StreamingMediaContextArguments arguments)
    : _arguments(std::move(arguments)) {
    }

    void setMode(Mode mode, bool keepBroadcast, bool unified) {
        if (_mode == mode && mode != Mode::None) {
            return;
        }
        if (_mode == Mode::Broadcast) {
            _keepingBroadcast = keepBroadcast;
            if (!keepBroadcast) {
                stop();
            }
        }
        _mode = mode;
        if (mode == Mode::Broadcast) {
            _keepingBroadcast = false;
            auto arguments = _arguments;
            arguments.isUnifiedBroadcast = unified;
            auto context = std::make_shared<StreamingMediaContext>(std::move(arguments));
            context->setActiveVideoChannels(_channels);
            for (const auto &entry : _volumes) {
                context->setVolume(entry.first, entry.second);
            }
            for (const auto &entry : _sinks) {
                for (const auto &sink : entry.second) {
                    context->addVideoSink(entry.first, sink);
                }
            }
            replaceContext(std::move(context));
        }
    }

    void updateRtcConnected(bool connected) {
        _rtcConnected = connected;
        if (_keepingBroadcast && connected && _mode == Mode::Rtc) {
            _keepingBroadcast = false;
            replaceContext(nullptr);
        }
    }

    bool isConnected() const {
        return _mode == Mode::Broadcast || _keepingBroadcast || (_mode == Mode::Rtc && _rtcConnected);
    }

    bool isBroadcast() const {
        return _mode == Mode::Broadcast;
    }

    bool isTransitioningToRtc() const {
        return _keepingBroadcast;
    }

    void stop() {
        _mode = Mode::None;
        _rtcConnected = false;
        _keepingBroadcast = false;
        replaceContext(nullptr);
    }

    void setVolume(uint32_t ssrc, double volume) {
        _volumes[ssrc] = volume;
        if (auto context = currentContext()) {
            context->setVolume(ssrc, volume);
        }
    }

    void setVideoChannels(const std::vector<VideoChannelDescription> &channels) {
        _channels.clear();
        for (const auto &channel : channels) {
            _channels.emplace_back(channel.maxQuality, channel.endpointId);
        }
        if (auto context = currentContext()) {
            context->setActiveVideoChannels(_channels);
        }
    }

    void addVideoSink(const std::string &endpoint, std::weak_ptr<rtc::VideoSinkInterface<webrtc::VideoFrame>> sink) {
        auto &sinks = _sinks[endpoint];
        sinks.erase(std::remove_if(sinks.begin(), sinks.end(), [](const auto &value) { return value.expired(); }), sinks.end());
        sinks.push_back(sink);
        if (auto context = currentContext()) {
            context->addVideoSink(endpoint, std::move(sink));
        }
    }

    void render(int16_t *samples, size_t count, size_t channels, uint32_t rate) {
        if (auto context = currentContext()) {
            _renderer.render([&context](int16_t *output, size_t frames, size_t channelCount, uint32_t sampleRate) {
                context->getAudio(output, frames, channelCount, sampleRate);
            }, samples, count, channels, rate);
        }
    }

private:
    std::shared_ptr<StreamingMediaContext> currentContext() {
        const std::lock_guard<std::mutex> lock(_mutex);
        return _context;
    }

    void replaceContext(std::shared_ptr<StreamingMediaContext> context) {
        // Destroy the old player outside the lock: its shutdown posts to the media thread.
        {
            const std::lock_guard<std::mutex> lock(_mutex);
            _context.swap(context);
        }
    }

    StreamingMediaContext::StreamingMediaContextArguments _arguments;
    Mode _mode = Mode::None;
    bool _keepingBroadcast = false;
    bool _rtcConnected = false;
    std::mutex _mutex;
    std::shared_ptr<StreamingMediaContext> _context;
    StreamingAudioRenderer _renderer;
    std::map<uint32_t, double> _volumes;
    std::vector<StreamingMediaContext::VideoChannel> _channels;
    std::map<std::string, std::vector<std::weak_ptr<rtc::VideoSinkInterface<webrtc::VideoFrame>>>> _sinks;
};

} // namespace tgcalls
