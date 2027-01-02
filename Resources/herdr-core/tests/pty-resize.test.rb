#!/usr/bin/env ruby
# Boundary checks for the OHOS TIOCSWINSZ patch used by herdr-core.
root = File.expand_path("../../..", __dir__)
patch = File.read(File.join(root, "Patches/herdr-core/0003-pty-resize-notify-winch.patch"))

def assert(condition, message)
  raise "assertion failed: #{message}" unless condition
end

def assert_equal(expected, actual, message = nil)
  assert(expected == actual, "#{message || 'values differ'}: expected #{expected.inspect}, got #{actual.inspect}")
end

assert(patch.include?("TIOCGWINSZ"), "patch must read the previous window size")
assert(patch.include?("previous.ws_row == size.ws_row"), "same-size repeated resize check missing")
assert(patch.include?("libc::ioctl(fd, libc::TIOCSWINSZ as _, &size) != 0"), "TIOCSWINSZ return value ignored")
assert(patch.include?("let fg = libc::tcgetpgrp(fd);"), "foreground group read missing")
assert(patch.include?("if fg > 0 {"), "guarded SIGWINCH condition missing")
assert(patch.include?("libc::killpg(fg, libc::SIGWINCH)"), "SIGWINCH send missing")

# Model the patched state transitions (same order as unix.rs).
def resize(winner, size: [24, 80], swinsz_ok: true, gwinsz_ok: true,
           kernel_notify: false)
  signals = []
  return signals if gwinsz_ok && winner[:size] == size
  return signals unless swinsz_ok
  winner[:size] = size
  signals << [:kernel, winner[:fg]] if kernel_notify
  fg = winner[:fg]
  signals << [:manual, fg] if fg > 0
  signals
end

w = { size: [24, 80], fg: 101 }
# Same-size repeated resize is a no-op: no ioctl notification, no duplicate signal.
assert_equal [], resize(w), "same-size resize should be silent"
assert_equal [], resize(w, size: [24, 80]), "repeated same-size resize should be silent"
# Invalid/closed master or failing ioctl returns without signaling.
assert_equal [], resize(w, size: [30, 100], swinsz_ok: false), "failed ioctl must not signal"
assert_equal [24, 80], w[:size], "failed ioctl must not update size"
# Foreground group switch: the new job gets the signal, selected after the ioctl.
w[:fg] = 202
assert_equal [[:manual, 202]], resize(w, size: [30, 100]), "new foreground group should be signaled"
assert_equal [30, 100], w[:size], "successful ioctl should update size"
# Kernel-native notification still reaches the current foreground group, and a
# failed ioctl never sends a fallback signal even if the kernel made no noise.
assert_equal [[:kernel, 202], [:manual, 202]], resize(w, size: [40, 120], kernel_notify: true), "kernel and fallback notification target"
assert_equal [], resize(w, size: [50, 140], swinsz_ok: false, kernel_notify: false), "failed resize with no kernel note"
w[:fg] = -1
assert_equal [], resize(w, size: [60, 160]), "no foreground group must not signal"

puts "herdr pty resize tests: ok"
