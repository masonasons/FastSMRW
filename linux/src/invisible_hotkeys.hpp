#pragma once

#include <gdk/gdk.h>
#include <atomic>
#include <bitset>
#include <functional>
#include <string>
#include <thread>
#include <unordered_map>
#include <vector>

namespace fastsmgtk {

// Global shortcuts via evdev, with X11 raw key events when evdev is unavailable.
// Neither takes keyboard focus from the active app, so its window stays active.
class InvisibleHotkeys {
public:
    using ActionFn = std::function<void(const std::string& action)>; // main thread

    ~InvisibleHotkeys() { stop(); }

    // Starts listening with the given canonical-keystring -> action bindings.
    // Returns false when no keyboard device could be opened (not installed /
    // no permission); `error` then says why, for an announcement.
    bool start(std::unordered_map<std::string, std::string> bindings, ActionFn on_action,
               std::string& error);
    void stop();
    bool running() const { return running_.load(); }

private:
    // Modifier state; combo() gives the canonical keystring for a key's initial
    // press (value 1), or "" for releases (0), repeats (2) and unknown keys.
    struct KeyState {
        bool ctrl = false, alt = false, shift = false, win = false;
        std::string combo(unsigned linux_code, int value);
    };

    void run();
    bool start_x11();
    void stop_x11();
    static GdkFilterReturn filter_x11(GdkXEvent* event, GdkEvent*, gpointer data);
    int x11_opcode_ = -1; // XInput extension opcode while listening on X11
    KeyState x11_keys_;
    std::bitset<256> x11_down_; // X keycodes held, to tell repeats from presses

    std::unordered_map<std::string, std::string> bindings_;
    ActionFn on_action_;
    std::vector<int> fds_;
    int wake_pipe_[2] = {-1, -1};
    std::thread thread_;
    std::atomic<bool> running_{false};
};

} // namespace fastsmgtk
