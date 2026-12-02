# frozen_string_literal: true

require "patch"

# Reuse Homebrew's patch loading, target validation and sandbox. Require exact
# context while applying each patch to the disposable staged source so that
# later patches see any changes made by earlier patches.
module StrictAutobumpPatch
  def apply(text, strip:, base:)
    ensure_targets_within!(text, strip:, base:)
    Sandbox.capture("patch", args: ["-g", "0", "-f", "-#{strip}", "--fuzz=0"],
                    input: text, write_paths: [base], chdir: base, print_stdout: true)
  end
end

Patch.singleton_class.prepend(StrictAutobumpPatch)
formula = Formulary.factory(ARGV.fetch(0))
patched_resources = formula.resources.select { |resource| resource.patches.any? }

if formula.patchlist.any?
  formula.brew { formula.patch }
end
patched_resources.each { |resource| resource.stage {} }
