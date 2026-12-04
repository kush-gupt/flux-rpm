Name:    flux-core
Version: 0.92.0
Release: 2%{?dist}
Summary: Flux Resource Manager Framework
License: LGPL-3.0-only
URL:     https://github.com/flux-framework/flux-core
Source0: %{url}/releases/download/v%{version}/%{name}-%{version}.tar.gz

# LTO causes a bunch of tests to fail so it should not be used
%global _lto_cflags %{nil}

# Disable strict-aliasing optimizations - upstream uses bundled libev which has
# known strict-aliasing violations. Upstream already uses -Wno-strict-aliasing
# in their build but Fedora's optflags adds -O2 which enables -fstrict-aliasing.
%global build_cflags %{build_cflags} -fno-strict-aliasing

%global cffi_minver        1.1
%global ply_minver         3.9
%global pyyaml_minver      3.10

BuildRequires: pkgconfig(flux-security) >= 0.16.0

BuildRequires: pkgconfig(libzmq) >= 4.2.0
BuildRequires: pkgconfig(jansson) >= 2.11
BuildRequires: pkgconfig(hwloc) >= 2.1.0
BuildRequires: pkgconfig(sqlite3) >= 3.6.0
BuildRequires: pkgconfig(bash-completion)
BuildRequires: pkgconfig(liblz4)
BuildRequires: pkgconfig(uuid)
BuildRequires: pkgconfig(ncurses)
BuildRequires: pkgconfig(libarchive)
BuildRequires: pkgconfig(systemd)
BuildRequires: (lua-devel >= 5.1 and lua-devel < 5.6)
BuildRequires: munge-devel
BuildRequires: lua-posix

# for _tmpfilesdir
BuildRequires: systemd-rpm-macros

# for chrpath
BuildRequires: chrpath

# file(1) classifies ELF binaries during rpath removal in %%install
BuildRequires: file

# rely on autoreq for most dependencies
Requires: lua-posix
Requires: python3-cffi >= %{cffi_minver}
Requires: python3-pyyaml >= %{pyyaml_minver}
Requires: python3-ply >= %{ply_minver}

# cron.daily dump/gc scripts (rpmlint missing-dependency-to-crontabs)
Requires: crontabs

# The python3-flux subpackage was merged into the main package in
# 0.81.0-3; replace any orphaned copy left over from older builds
Obsoletes: python3-flux < 0.81.0-3
Provides:  python3-flux = %{version}-%{release}

# flux-core builds an embedded copy of libev (src/common/libev); the
# Fedora bundling guidelines require declaring it. Check the version
# (EV_VERSION_MAJOR/MINOR in src/common/libev/ev.h) on version bumps.
Provides: bundled(libev) = 4.33

BuildRequires: python3-devel >= 3.6
BuildRequires: python3-cffi >= %{cffi_minver}
BuildRequires: python3-pyyaml >= %{pyyaml_minver}
BuildRequires: python3-ply >= %{ply_minver}
BuildRequires: python3-setuptools
BuildRequires: python3-sphinx >= 1.6.7
BuildRequires: python3-sphinx_rtd_theme
BuildRequires: python3-docutils >= 0.11.0

BuildRequires: autoconf
BuildRequires: automake
BuildRequires: libtool
BuildRequires: make
BuildRequires: gcc
BuildRequires: gcc-c++

# Required for en_US.UTF-8 locale during documentation build
BuildRequires: glibc-langpack-en

%description
Flux Framework is a suite of projects, tools and libraries which may
be used to build site-custom resource managers at High Performance
Computing sites.

flux-core implements the communication layer and lowest level services
and interfaces for the Flux resource manager framework. It consists of
a distributed message broker and plug-in comms modules that implement
various distributed services.

%package devel
Summary: Development files for %{name}
Requires: %{name}%{?_isa} = %{version}-%{release}

%description devel
Development files for %{name}.

%prep
%autosetup -n %{name}-%{version} -p1

%build
export LC_ALL=en_US.UTF-8

%configure \
    --with-systemdsystemunitdir=%{_unitdir} \
    --with-flux-security \
    --enable-broken-locale-mode \
    --disable-static

%make_build

%install
%make_install

# Remove rpath from all binaries and libraries
find %{buildroot} \
    -type f -exec \
    sh -c "file {} | grep -Pi ': elf (32|64)-bit' > /dev/null" \; -print | \
    xargs -I{} chrpath -d {} 2>/dev/null || true

# do not package .la files
find %{buildroot} -name '*.la' -delete

# Python subcommand permissions - flux requires .py files to be executable
# (checked via access(path, R_OK|X_OK) in exec_subcommand_py)
find %{buildroot}%{_libexecdir}/flux/cmd -name '*.py' -exec chmod 755 {} \;
find %{buildroot}%{_libexecdir}/flux/modprobe -name '*.py' -exec chmod 755 {} \;

# Create directories owned by package
mkdir -p -m 0755 %{buildroot}%{_sysconfdir}/flux/rc3.d
mkdir -p -m 0755 %{buildroot}%{_sysconfdir}/flux/rc1.d

%check
# Tests cannot run in mock/koji build environments because:
#   - t0000-sharness.t (sharness framework self-test) fails due to output
#     format differences in sub-tests run within isolated environments
#   - Most tests use test_under_flux which starts a flux broker instance,
#     requiring capabilities not available in mock/koji builds
#   - Tests like t0022-jj-reader.t use "flux run --dry-run" requiring the
#     flux command with proper environment setup (FLUX_BUILD_DIR, etc.)
:

%ldconfig_scriptlets

%post
%systemd_post flux.service
# Create tmpfiles (e.g. /run/flux) at install time instead of next boot
%tmpfiles_create %{_tmpfilesdir}/flux.conf

%preun
# Stop the flux service on both removal and upgrade if active
if /usr/bin/systemctl is-active --quiet flux.service 2>/dev/null; then
    echo "Stopping Flux systemd unit due to upgrade/removal..."
    echo "For progress, check: systemctl status flux"
    /usr/bin/systemctl stop flux.service
fi
%systemd_preun flux.service

%postun
%systemd_postun_with_restart flux.service

%files
%license LICENSE
%license %{python3_sitearch}/flux/utils/dataclasses/LICENSE.txt
%doc README.md NEWS.md

# commands + other executables
%{_bindir}/flux
%{_bindir}/flux-python

# libexec directory - includes cmd/, modprobe/, shell, etc.
%{_libexecdir}/flux

# this package owns top level libdir/flux
%dir %{_libdir}/flux

# connectors + comms modules
%{_libdir}/flux/connectors
%{_libdir}/flux/modules

# job-manager plugins
%{_libdir}/flux/job-manager

# libs
%{_libdir}/lib%{name}.so.2
%{_libdir}/lib%{name}.so.2.0.0
%{_libdir}/libflux-idset.so.1
%{_libdir}/libflux-idset.so.1.0.0
%{_libdir}/libflux-optparse.so.1
%{_libdir}/libflux-optparse.so.1.0.0
%{_libdir}/libflux-schedutil.so.1
%{_libdir}/libflux-schedutil.so.1.0.0
%{_libdir}/libflux-hostlist.so.1
%{_libdir}/libflux-hostlist.so.1.0.0
%{_libdir}/libflux-taskmap.so.1
%{_libdir}/libflux-taskmap.so.1.0.0
%{_libdir}/libflux-resourcecount.so.1
%{_libdir}/libflux-resourcecount.so.1.0.0

# pmi libs required in base pkg not devel
%{_libdir}/flux/libpmi.so
%{_libdir}/flux/libpmi.so.0
%{_libdir}/flux/libpmi.so.0.0.0
%{_libdir}/flux/libpmi2.so
%{_libdir}/flux/libpmi2.so.0
%{_libdir}/flux/libpmi2.so.0.0.0

# doc + "flux help" config file (json)
%{_mandir}/man1/*.1*
%{_mandir}/man5/*.5*
%{_mandir}/man7/*.7*
%{_datadir}/flux

# tmpfiles config
%{_tmpfilesdir}/flux.conf

# cronfiles: executable scripts run by cron, not config files.
# Intentionally not %%config (would trigger executable-marked-as-config-file).
# rpmlint filters:
#   non-conffile-in-etc /etc/cron.daily/50-flux-dump
#   non-conffile-in-etc /etc/cron.daily/51-flux-gc
%{_sysconfdir}/cron.daily/50-flux-dump
%{_sysconfdir}/cron.daily/51-flux-gc

# bash completions
%{_datadir}/bash-completion/completions/flux

# lua binding/modules
%{_libdir}/lua/*/flux.so
%{_datadir}/lua/*/flux
%{_datadir}/lua/*/fluxometer
%{_datadir}/lua/*/fluxometer.lua

# rc scripts (legacy, pre-0.78.0)
%dir %{_sysconfdir}/flux
%dir %{_sysconfdir}/flux/rc1.d
%dir %{_sysconfdir}/flux/rc3.d

# modprobe configuration dirs (sysconfdir for admin overrides)
%dir %{_sysconfdir}/flux/modprobe
%dir %{_sysconfdir}/flux/modprobe/modprobe.d
%dir %{_sysconfdir}/flux/modprobe/rc1.d
%dir %{_sysconfdir}/flux/modprobe/rc3.d

# systemd unit file(s)
%{_unitdir}/flux.service
%{_unitdir}/flux-housekeeping@.service
%{_unitdir}/flux-prolog@.service
%{_unitdir}/flux-epilog@.service

# shell
%dir %{_sysconfdir}/flux/shell
%dir %{_sysconfdir}/flux/shell/lua.d
%dir %{_sysconfdir}/flux/shell/lua.d/mpi
%config(noreplace) %{_sysconfdir}/flux/shell/initrc.lua
# lua.d plugins: shipped Lua plugin code loaded by the shell, not user config.
# (initrc.lua above is the user-customizable entry point and is %%config.)
# Intentionally not %%config.
# rpmlint filters:
#   non-conffile-in-etc /etc/flux/shell/lua.d/
%{_sysconfdir}/flux/shell/lua.d/*.lua
%{_sysconfdir}/flux/shell/lua.d/mpi/*.lua

# python bindings
%{python3_sitearch}/flux
%{python3_sitearch}/_flux
%{_libdir}/flux/python*

%files devel
# devel
%{_libdir}/pkgconfig/%{name}.pc
%{_libdir}/pkgconfig/flux-pmi.pc
%{_libdir}/pkgconfig/flux-optparse.pc
%{_libdir}/pkgconfig/flux-idset.pc
%{_libdir}/pkgconfig/flux-schedutil.pc
%{_libdir}/pkgconfig/flux-hostlist.pc
%{_libdir}/pkgconfig/flux-taskmap.pc
%{_libdir}/pkgconfig/flux-resourcecount.pc
%{_libdir}/*.so
%{_includedir}/flux
%{_mandir}/man3/*.3*

%changelog
* Thu Dec 03 2026 Kush Gupta <kushalgupta@gmail.com> - 0.92.0-2
- Mark vendored python dataclasses LICENSE.txt as %%license (fedora-review)
- Escape %%config in %%files comments (rpmlint macro-in-comment)

* Thu Dec 03 2026 github-actions[bot] <github-actions[bot]@users.noreply.github.com> - 0.92.0-1
- Update to v0.92.0
- Raise flux-security BuildRequires to >= 0.16.0 (required by flux-core 0.92.0)
- Allow lua-devel < 5.6: upstream 0.92.0 supports Lua 5.5, fixes fedora-45 and rawhide builds
- python: switch ingest validator to use libresourcecount
- support drop-in bash completions for external commands
- libidset: conform to RFC 22 changes for unordered input
- job-manager: add non-pack variants of the jobtap event post and jobspec update functions
- libsubprocess: support on_sigstatus callback
- Fix: job-info: validate service name in shell.init events
- Fix: shell: answer requests that arrive during shell exit
- Fix: shell: only connect to broker with a local:// URI

* Wed Nov 04 2026 github-actions[bot] <github-actions[bot]@users.noreply.github.com> - 0.91.0-1
- Update to v0.91.0
- Package new libflux-resourcecount library and its pkg-config file
- jobtap: add flux_jobtap_dependency_check () for checking a dependency in a job
- shell: add support for PMI-1.2 and group barriers
- shell: factor out PMI kvs for use by other process managers
- support queue membership by hostlist
- python: add parse_timestamp()
- Fix: broker: stop shutdown timer on entry to FINALIZE
- Fix: libresourcecount: validate min for '^' operator and add libresourcecount_bounded_last ()
- Fix: libsubprocess: check error paths

* Thu Oct 08 2026 github-actions[bot] <github-actions[bot]@users.noreply.github.com> - 0.90.0-1
- Update to v0.90.0
- rewrite flux-run-{prolog,epilog,housekeeping} in Python and restrict environment
- flux-sproc: add more information to ps output
- allow signal sent at job expiration to be overridden with --signal=SIG@0
- sdexec: derive unique unit name from subprocess label
- job-manager: add queues.update jobtap callback
- Fix: shell: require J to be signed by the shell's user
- Fix: libsubprocess: enforce signing mechanism when request signing required in subprocess server
- Fix: fix sudo flux sproc failure on system instance

* Thu Sep 03 2026 github-actions[bot] <github-actions[bot]@users.noreply.github.com> - 0.89.0-1
- Update to v0.89.0
- kvs: enable nightly garbage collection on system instance
- support sdexec.allowed-devices to extend allowed devices for all jobs when sdexec-constrain-resources is set
- job-manager: add effective queue policy to the queue-list RPC
- return effective queue config in job-manager.queue-list and use it in flux resource and frobnicator
- sdexec: add background task support
- Fix: libpmi: conform to recent RFC 13 version handshake changes
- Fix: fix mismatched pack/unpack format specifiers and arguments
- Fix: fix segfault in flux job eventlog --follow
- Package 50-flux-dump (cron.daily)
- Package 51-flux-gc (cron.daily)
- Drop kvs-backup.cron (no longer installed)
- Require crontabs for cron.daily dump/gc scripts

* Mon Aug 10 2026 Cursor Agent <cursoragent@cursor.com> - 0.88.0-2
- Add Obsoletes/Provides for the python3-flux subpackage merged into the
  main package in 0.81.0-3, so upgrades replace the orphaned package
- Declare Provides: bundled(libev) = 4.33 per the bundling guidelines
- Drop BuildRequires only used by 'make check' (aspell, aspell-en,
  hostname, man-db, jq, which, procps-ng); the %%check section does not
  run tests. Keep file, which the rpath removal in %%install uses
- Replace wildcard tmpfiles/systemd-unit globs in %%files with explicit
  file lists

* Thu Aug 06 2026 github-actions[bot] <github-actions[bot]@users.noreply.github.com> - 0.88.0-1
- Update to v0.88.0
- job-exec: support reloading with running jobs
- job-manager: pick up queue config changes on reload
- add subprocess server caching of output for waitable subprocesses
- job-exec: handle shell barrier as an RPC
- libsubprocess: add attach for background processes
- Fix: pmi: fix possible nonzero exit after abort
- Fix: libsubprocess: disable input for background subprocesses
- Fix: job-exec: fix job private namespace checkpoint to survive offline garbage collection

* Mon Aug 3 2026 Sam Maloney <s.maloney@fz-juelich.de> - 0.87.0-3
- Bump version requirements for libzmq to 4.2.0 and hwloc to 2.1.0

* Sat Aug 01 2026 Cursor Agent <cursoragent@cursor.com> - 0.87.0-2
- Run systemd-tmpfiles --create for flux.conf in %%post so runtime
  directories exist at install time instead of after the next boot

* Fri Jul 10 2026 github-actions[bot] <github-actions[bot]@users.noreply.github.com> - 0.87.0-1
- Update to v0.87.0
- content: add online garbage collection
- shell: add new shell.tasks-complete callback and use it to disable exit-timeout
- flux-restore: pipeline content store requests
- job-manager: pipeline KVS lookups when reloading jobs on restart
- add node topology aware scheduling
- Fix: etc: update bash completions
- Fix: sdexec: reap orphan sdproc transient unit on post-start check failure
- Fix: zlistx_sort() sorting bug

* Thu Jun 04 2026 github-actions[bot] <github-actions[bot]@users.noreply.github.com> - 0.86.0-1
- Update to v0.86.0
- zeromq zerocopy for message parts >= 64kB
- cmd scripts now have proper shebangs (upstream #7643)
- namespace package extension via pkgutil (upstream #7633)
- Fix: librlist overzealous GPU duplicate check when loading topology

* Thu May 28 2026 Kush Gupta <kugupta@redhat.com> - 0.85.0-1
- Update to v0.85.0
- Bump jansson requirement to >= 2.11 (upstream #7554)
- sdexec device containment, CLI plugins, afterstart dependency scheme

* Fri Mar 13 2026 Sam Maloney <s.maloney@fz-juelich.de> - 0.83.1-3
- Clean up requirements and dependency versions

* Fri Mar 13 2026 Sam Maloney <s.maloney@fz-juelich.de> - 0.83.1-2
- Disable LTO and strict-aliasing optimizations

* Wed Mar 11 2026 Kush Gupta <kugupta@redhat.com> - 0.83.1-1
- Update to v0.83.1
- NO_COLOR support, Python userid/rolemask getters, module loader helpers

* Wed Feb 11 2026 Kush Gupta <kugupta@redhat.com> - 0.82.0-1
- Update to v0.82.0
- Drop const-correctness patch (merged upstream)

* Tue Feb 10 2026 Sam Maloney <s.maloney@fz-juelich.de> - 0.81.0-3
- Remove python3-flux sub-package; main flux-core package needs bindings

* Thu Jan 15 2026 Kush Gupta <kugupta@redhat.com> - 0.81.0-2
- Add const-correctness patch for C23 compatibility (fixes #7262)
- Backport from upstream PR #7263

* Wed Dec  3 2025 Mark A. Grondona <mgrondona@llnl.gov> - 0.81.0-1
- bump version to v0.81.0

* Tue Nov  4 2025 Mark A. Grondona <mgrondona@llnl.gov> - 0.80.0-1
- bump version to v0.80.0
- remove bash completions workaround
- add python3-cffi, python3-yaml, python3-ply to Requires

* Thu Oct  9 2025 Mark A. Grondona <mgrondona@llnl.gov> - 0.79.0-2
- emit message on preun script that Flux will be shut down

* Wed Oct  8 2025 Mark A. Grondona <mgrondona@llnl.gov> - 0.79.0-1
- bump version to v0.79.0
- add systemd postun script to shutdown Flux

* Thu Sep  4 2025 Mark A. Grondona <mgrondona@llnl.gov> - 0.78.0-1
- bump version to v0.78.0
