class RiftPlus < Formula
  desc "Tiling window manager for macOS (rift fork with extra patches)"
  homepage "https://github.com/performave/rift-plus"
  version "0.5.10-plus.9"
  # Interpolated so the release workflow only has to rewrite `version`.
  url "https://github.com/performave/rift-plus/releases/download/v#{version}/rift-plus-universal-macos-#{version}.tar.gz"
  sha256 "0b4c52b62f3dfc0b83908fd49490e1dfa55250fbc66883927e254f96761dff90"
  license "Apache-2.0"

  # Only a --HEAD build compiles anything; release installs are a prebuilt
  # universal binary and must not drag in a Rust toolchain.
  head do
    url "https://github.com/performave/rift-plus.git", branch: "main"
    depends_on "rust" => :build
  end

  # No version floor. The one macOS 26 API in rift (NSGlassEffectView, behind
  # the opt-in drop overlay) is guarded at run time and degrades to no overlay,
  # so nothing here hard-requires Tahoe -- but that is also the only version
  # this fork is developed and tested against.

  # NOTE: this installs `rift` and `rift-cli` and so collides with the upstream
  # `rift` formula in acsandmann/tap. We deliberately do NOT declare
  # `conflicts_with "acsandmann/tap/rift"`: resolving it loads that formula,
  # and Homebrew's tap trust refuses to load anything from an untrusted
  # third-party tap with an UntrustedTapError the conflict check does not
  # rescue -- so on a machine that has acsandmann/tap tapped but not trusted
  # (the default) the install dies before it starts. Homebrew's keg
  # link-collision check covers the collision instead, and the caveats below
  # spell out the migration.

  def install
    if build.head?
      system "cargo", "build", "--release", "--locked", "--bins"
      # A source build is unsigned, and macOS pins the Accessibility grant to
      # the binary's designated requirement -- an ad-hoc signature ties it to a
      # cdhash that every rebuild changes, so Accessibility is lost on each
      # upgrade. A release tarball avoids this only when CI signed it with a
      # certificate (the source repo's MACOS_SIGNING variable). An ad-hoc
      # release has the same problem, and the caveats say so.
      if File.exist?("scripts/bundle-app.sh")
        # The assembly the release workflow uses, so a --HEAD install has the
        # same layout as a release one. The bundle is signed whole.
        system "scripts/bundle-app.sh", "target/release/rift", "Rift.app"
        system "codesign", "--force", "--sign", "-", "Rift.app"
      else
        cp "target/release/rift", "rift"
        system "codesign", "--force", "--sign", "-", "rift"
      end
      cp "target/release/rift-cli", "rift-cli"
      system "codesign", "--force", "--sign", "-", "rift-cli"
      opoo "a --HEAD build is ad-hoc signed; expect to re-grant Accessibility after every upgrade"
    end
    # A release holds Rift.app from the first that ships the app on, and bare
    # binaries before it. Both are installed as they come, so this formula can
    # go out ahead of the release that changes the archive.
    if File.directory?("Rift.app")
      prefix.install "Rift.app"
      bin.install_symlink prefix/"Rift.app/Contents/MacOS/rift"
      bin.install "rift-cli"
    else
      bin.install "rift", "rift-cli"
    end
    pkgshare.install "rift.default.toml"
  end

  # Installed as an app: rift runs from the bundle in the keg. Asked of the
  # linked keg, which is the installed one even when the tap has a newer
  # version than the Cellar holds.
  def bundled?
    keg = opt_prefix.exist? ? opt_prefix : prefix
    (keg/"Rift.app").directory?
  end

  # macOS keys a bare executable's Accessibility grant on its path as well as
  # its signature, and a keg's path carries the version -- opt_bin is only a
  # symlink into it. Every upgrade looked like a new program and asked for the
  # grant again. So a bare install's service runs a copy at a path that never
  # changes, and a certificate signature, the same in every release, carries
  # the grant from one version to the next. An app's grant is keyed on its
  # bundle id and signature instead, so the app runs where it is installed.
  # An ad-hoc signature carries nothing either way: its requirement is the
  # build's own hash.
  def service_binary
    return opt_prefix/"Rift.app/Contents/MacOS/rift" if bundled?

    var/"rift-plus/rift"
  end

  # What to approve under Accessibility.
  def grant_target
    return opt_prefix/"Rift.app" if bundled?

    service_binary
  end

  # The fixed-path copy a bare install's service ran.
  def legacy_service_copy
    var/"rift-plus/rift"
  end

  # A release is ad-hoc signed when the source repo's MACOS_SIGNING says so,
  # and a --HEAD build always is. Asked of the binary itself rather than
  # assumed, so the caveats follow whatever the release actually is.
  def adhoc_signed?
    return false unless (bin/"rift").exist?

    Utils.safe_popen_read("/usr/bin/codesign", "-dv", (bin/"rift").to_s, err: :out)
         .include?("Signature=adhoc")
  rescue ErrorDuringExecution
    false
  end

  def post_install
    return if bundled?

    service_binary.dirname.mkpath
    staged = service_binary.dirname/".rift.new"
    rm staged if staged.exist?
    cp bin/"rift", staged
    # Renamed into place, never copied over: overwriting the file a running
    # rift was started from invalidates its code pages, and the kernel kills
    # it. The running one keeps the old file until the service restarts.
    File.rename(staged, service_binary)
  end

  # The text bends to what is actually on the machine: a leftover upstream
  # keg, or a sudoers rule pinned to whatever binary was here before. Each of
  # those is a step people otherwise find out about from a silent failure.
  def caveats
    text = <<~EOS
      This is rift-plus, a fork of rift. It installs `rift` and `rift-cli` and
      conflicts with the upstream `rift` formula (acsandmann/tap).
    EOS

    if (HOMEBREW_CELLAR/"rift").directory?
      text += <<~EOS

        The upstream `rift` formula is still installed. Nothing here needs it,
        and its service, if running, is a second window manager fighting this
        one. Remove it:
          brew services stop rift
          brew uninstall rift
        rift-plus reads the same ~/.config/rift/config.toml, so the config
        carries over. macOS may ask for the Accessibility grant once more, as
        the binary's path changed.
      EOS
    end

    text += <<~EOS

      Grant Accessibility to rift the first time, or it runs and silently does
      nothing:
        System Settings > Privacy & Security > Accessibility

      Copy the example configuration:
        mkdir -p ~/.config/rift
        cp #{opt_pkgshare}/rift.default.toml ~/.config/rift/config.toml

      To run it under launchd:
        brew services start rift-plus
    EOS

    text += if bundled?
      <<~EOS

        rift is installed as an app, #{grant_target}, and the service runs
        it there. macOS keys its Accessibility grant on the app rather than on
        a path, so the grant carries across upgrades. It is the `rift` entry
        for that app you approve.
      EOS
    else
      <<~EOS

        The service runs its own copy of rift, #{service_binary}, whose path
        stays the same across upgrades so the Accessibility grant can too. It is
        that entry you approve; if an older `rift` from the Cellar is still
        listed there, it can be removed.
      EOS
    end

    if bundled? && legacy_service_copy.exist?
      text += <<~EOS

        Coming from a release before the app: approve rift once more, as the
        app is new to macOS, then restart the service so it runs the app:
          brew services restart rift-plus
        The old entry, for #{legacy_service_copy}, can then be removed from
        Accessibility, and the copy itself deleted:
          rm #{legacy_service_copy}
      EOS
    end

    if adhoc_signed?
      text += <<~EOS

        This rift is ad-hoc signed. macOS ties an
        ad-hoc binary's grant to that exact build, so after every upgrade the
        Accessibility entry no longer matches, even if it still shows as
        allowed. rift then exits at start and launchd keeps restarting it.
        After each upgrade, remove the entry (-), add #{grant_target}
        again (+), and:
          brew services restart rift-plus
      EOS
    end

    text += <<~EOS

      Logs are at /tmp/rift_<user>.[out|err].log

      This fork ships its own scripting addition, which is what makes moving a
      window to another space, and creating/destroying spaces, work at all on
      macOS 26. It needs SIP's filesystem and debugging protections disabled and
      the `-arm64e_preview_abi` boot-arg. Let rift re-inject it on every start
      -- it does not survive a reboot or a Dock restart -- in
      ~/.config/rift/config.toml:
        run_on_start = ["sudo rift sa load"]

      launchd has no tty for sudo's password, so install the passwordless rule.
      It is pinned to this exact binary, so this has to run again after every
      install or upgrade of rift-plus:
        sudo rift sa install-sudoers
    EOS

    if File.exist?("/private/etc/sudoers.d/rift")
      text += <<~EOS
        There is already such a rule, pinned to the binary that was here
        before; it does not authorize this one until you do.
      EOS
    end

    text + <<~EOS

      Check both the payload and the rule with:
        rift sa status

      Uninstalling: `brew uninstall` cannot reach the root-owned bundle and
      sudoers rule, so take them out first, while `rift` is still here to do it:
        sudo rift sa uninstall
        brew services stop rift-plus
        brew uninstall rift-plus
    EOS
  end

  service do
    # The service block sees only a few of the formula's paths; f is the rest.
    run f.service_binary
    environment_variables PATH: std_service_path_env, LANG: "en_US.UTF-8"
    keep_alive true
    process_type :interactive
    require "etc"
    user = begin
      Etc.getpwuid(Process.uid).name
    rescue
      "unknown"
    end
    log_path "/tmp/rift_#{user}.out.log"
    error_log_path "/tmp/rift_#{user}.err.log"
  end

  test do
    assert_match "rift", shell_output("#{bin}/rift-cli --help")
  end
end
