Name:    flux-sched
Version: 0.58.0
Release: 1%{?dist}
Summary: Job Scheduling Facility for Flux Resource Manager Framework
License: LGPL-3.0-only
URL:     https://github.com/flux-framework/flux-sched
Source0: %{url}/releases/download/v%{version}/%{name}-%{version}.tar.gz

# Can't use binary annotations for some reason:
%undefine _annotated_build

ExcludeArch: ppc64le

%global flux_core_minver 0.78.0
%global boost_minver     1.66
%global pyyaml_minver    3.10

BuildRequires: pkgconfig(flux-core) >= %{flux_core_minver}
BuildRequires: cmake >= 3.18
BuildRequires: gcc-c++
# flux-sched requires GCC 12+ for C++20 features
%if 0%{?rhel} == 9
BuildRequires: gcc-toolset-13-gcc-c++
%endif
BuildRequires: pkgconfig(jansson) >= 2.11
BuildRequires: pkgconfig(hwloc) >= 2
BuildRequires: pkgconfig(yaml-cpp) >= 0.5.1
BuildRequires: pkgconfig(libedit) >= 3.0
BuildRequires: pkgconfig(uuid)

BuildRequires: boost-devel >= %{boost_minver}
BuildRequires: boost-graph >= %{boost_minver}

BuildRequires: python3-devel >= 3.6
BuildRequires: python3-pyyaml >= %{pyyaml_minver}
BuildRequires: python3-sphinx
BuildRequires: python3-sphinx_rtd_theme
BuildRequires: python3-jsonschema >= 2.3.0

# Required for en_US.UTF-8 locale during build
BuildRequires: glibc-langpack-en

Requires: flux-core >= %{flux_core_minver}
Requires: python3-pyyaml >= %{pyyaml_minver}

%description
flux-sched contains the Fluxion graph-based scheduler for the Flux
Resource Manager Framework. It consists of the sched-fluxion-resource
and sched-fluxion-qmanager modules which handle graph-based resource
matching and queue management services, respectively.

%prep
%autosetup -p1 -n %{name}-%{version}

%build
export LC_ALL=en_US.UTF-8

# Enable gcc-toolset-13 on EL9 for C++20 support
%if 0%{?rhel} == 9
. /opt/rh/gcc-toolset-13/enable
%endif

# Avoid picking up non-system Python, which makes later detection of
# python libs and headers fail (since python3-devel package is specific
# to system Python)
export PYTHON=/usr/bin/python3

%cmake \
  -DCMAKE_INSTALL_SYSCONFDIR=%{_sysconfdir} \
  -DCMAKE_INSTALL_LIBDIR=%{_libdir} \
  -DCMAKE_BUILD_TYPE=RelWithDebInfo

%cmake_build

# Man pages are no longer built by default since 0.53.0 (the docs
# target lost its ALL attribute upstream); build them explicitly.
%cmake_build --target manpages

%check
# Tests cannot run in mock/koji build environments because:
#   - t0000-sharness.t (sharness framework self-test) fails due to output
#     format differences in sub-tests run within isolated environments
#   - All other tests require a running flux broker instance with fluxion
#     scheduler modules loaded, which isn't available in mock/koji builds
:

%install
%cmake_install
find %{buildroot} -name '*.la' -delete

# Python subcommand permissions - flux requires .py files to be executable
# (checked via access(path, R_OK|X_OK) in exec_subcommand_py)
# These files are run through `flux python` wrapper, not directly.
find %{buildroot}%{_libexecdir}/flux/cmd -name '*.py' -exec chmod 755 {} \;

%ldconfig_scriptlets

%files
%license LICENSE
%doc README.md NEWS.md

# rc1,3 hooks for fluxion: executable scripts, so intentionally not %%config
# (rpmlint executable-marked-as-config-file; stale local edits would break
# module loading on upgrade)
# rpmlint filters:
#   non-conffile-in-etc /etc/flux/rc1.d/01-sched-fluxion
#   non-conffile-in-etc /etc/flux/rc3.d/01-sched-fluxion
%{_sysconfdir}/flux/rc1.d/01-sched-fluxion
%{_sysconfdir}/flux/rc3.d/01-sched-fluxion
%config(noreplace) %{_sysconfdir}/flux/modprobe/modprobe.d/fluxion.toml
# fluxion.py: Python plugin module (code), not config; intentionally not %%config.
# rpmlint filters:
#   non-conffile-in-etc /etc/flux/modprobe/rc1.d/fluxion.py
%{_sysconfdir}/flux/modprobe/rc1.d/fluxion.py
%{_libdir}/flux/modules/sched-fluxion-qmanager.so
%{_libdir}/flux/modules/sched-fluxion-resource.so
%{_libdir}/flux/modules/sched-fluxion-feasibility.so
%{_libdir}/flux/libreapi_cli.so

# flux-ion-R
%{_libexecdir}/flux/cmd/flux-ion-R.py
# flux-ion-resource
%{_libexecdir}/flux/cmd/flux-ion-resource.py
%{python3_sitelib}/fluxion
%{_libdir}/flux/python*

# other libs
%global nopatchversion %(longver=%{version}; shortver=${longver%.*}; echo ${shortver})
%{_libdir}/libfluxion-data.so.%{version}
%{_libdir}/libfluxion-data.so.%{nopatchversion}
%{_libdir}/libsched-fluxion-resource-module.so

# docs
%{_mandir}/man5/*

%changelog
* Mon Dec 07 2026 github-actions[bot] <github-actions[bot]@users.noreply.github.com> - 0.58.0-1
- Update to v0.58.0
- Fix: traverser: fix a hang and a crash in subgraph removal
- Fix: testsuite: use updated invalid idset input
- Fix: qmanager: a free in one queue must reconsider blocked jobs in every queue
- Fix: reapi: reject duplicate jobid in reapi_cli match

* Thu Dec 03 2026 Kush Gupta <kushalgupta@gmail.com> - 0.57.0-2
- Escape %%config in a %%files comment (rpmlint macro-in-comment)

* Thu Nov 05 2026 github-actions[bot] <github-actions[bot]@users.noreply.github.com> - 0.57.0-1
- Update to v0.57.0
- resource: address partial property RPC success
- Fix: t/scripts: update waitfile to match core

* Wed Oct 07 2026 github-actions[bot] <github-actions[bot]@users.noreply.github.com> - 0.56.0-1
- Update to v0.56.0
- resource: add R properties to JGF nodes
- Fix: resource: fix lost allocations on reload with rv1_shorthand
- Fix: resource: fix unguarded dereferences, improve exception safety and planner errno handling

* Wed Sep 09 2026 github-actions[bot] <github-actions[bot]@users.noreply.github.com> - 0.55.0-1
- Update to v0.55.0
- qmanager: support RFC 33 virtual queues
- Fix: Sweep vertices by jobid to ensure partial cancel correctness
- Fix: reapi: reopen interners for constructor graph load

* Tue Aug 11 2026 github-actions[bot] <github-actions[bot]@users.noreply.github.com> - 0.54.0-1
- Update to v0.54.0
- Add match_without_allocating match option
- qmanager: annotate jobs with sched.selection_type and update t_estimate for jobs
- traverser: support fractional durations
- Fix: dfu: Stop implicit subplan initialization for non-mutating match traversals

* Mon Aug 10 2026 Cursor Agent <cursoragent@cursor.com> - 0.53.0-3
- Drop BuildRequires only used by 'make check' (aspell, aspell-en,
  hostname, man-db, jq, which, file, gdb); the %%check section does not
  run tests

* Sat Aug 01 2026 Cursor Agent <cursoragent@cursor.com> - 0.53.0-2
- Install rc1.d/rc3.d fluxion hooks as regular files instead of %%config
  (executable scripts must not be config files)

* Tue Jul 28 2026 github-actions[bot] <github-actions[bot]@users.noreply.github.com> - 0.53.0-1
- Update to v0.53.0
- reapi: add add_subgraph and remove_subgraph functionality
- reapi: add optional match format parameter to cli find() and add C bindings
- reapi: implement update_allocate()
- reapi: add support for partial cancel with rv1exec match format
- reapi: add resource status get/set API
- Fix: dfu: prevent prune errno from overtaking traversal
- Fix: reader/jgf: vertex equality should ignore properties
- Fix: pass json_t objects instead of json strings for allocate_with_satisfiability
- Drop cmake-install-libdir-fix.patch (applied upstream in 0.53.0)
- Build manpages target explicitly (docs target no longer built by default)

* Mon Jun 15 2026 Kush Gupta <kushalgupta@gmail.com> - 0.52.0-2
- Drop gcc15-ice-workaround.patch (ICE fixed in GCC 15.2.1)

* Mon Jun 15 2026 github-actions[bot] <github-actions[bot]@users.noreply.github.com> - 0.52.0-1
- Update to v0.52.0
- reapi: add reapi_cli_match_with_jobid()
- reapi: add reapi_cli_clone()
- Fix: use constant strings where appropriate in some internal functions
- Fix: fix more errno violations

* Thu May 28 2026 Kush Gupta <kugupta@redhat.com> - 0.51.0-1
- Update to v0.51.0
- Bump jansson requirement to >= 2.11

* Fri Mar 13 2026 Sam Maloney <s.maloney@fz-juelich.de> - 0.49.0-2
- Clean up requirements and dependency versions

* Wed Feb 11 2026 Kush Gupta <kugupta@redhat.com> - 0.49.0-1
- Update to v0.49.0
- Add patch to fix CMake install LIBDIR on Fedora Rawhide (CMake 4.0+)

* Thu Jan 15 2026 Kush Gupta <kush-gupt@users.noreply.github.com> - 0.48.0-2
- Add patch to work around GCC 15 internal compiler error in scope_guard.hpp

* Wed Jan 7 2026 Kush Gupta <kush-gupt@users.noreply.github.com> - 0.48.0-1
- Update to flux-sched v0.48.0
- Add gcc-toolset-13 for EL9 builds (requires GCC 12+)
- Adapt spec for Fedora packaging

* Mon Sep 8 2025 James Corbett <corbett8@llnl.gov> - 0.47.0-1
- Bump release to flux-sched v0.47.0

* Tue Aug 5 2025 James Corbett <corbett8@llnl.gov> - 0.46.0-1
- Bump release to flux-sched v0.46.0

* Thu May 8 2025 James Corbett <corbett8@llnl.gov> - 0.45.0-1
- Bump release to flux-sched v0.45.0

* Mon Mar 31 2025 James Corbett <corbett8@llnl.gov> - 0.44.0-1
- Bump release to flux-sched v0.44.0

* Tue Mar 4 2025 James Corbett <corbett8@llnl.gov> - 0.43.0-1
- Bump release to flux-sched v0.43.0

* Mon Feb 10 2025 James Corbett <corbett8@llnl.gov> - 0.42.2-1
- Bump release to flux-sched v0.42.2

* Sat Feb 8 2025 James Corbett <corbett8@llnl.gov> - 0.42.1-1
- Bump release to flux-sched v0.42.1

* Thu Feb 6 2025 James Corbett <corbett8@llnl.gov> - 0.42.0-1
- Bump release to flux-sched v0.42.0

* Thu Jan 16 2025 James Corbett <corbett8@llnl.gov> - 0.41.0-2
- Drop unused boost dependencies

* Wed Jan 15 2025 James Corbett <corbett8@llnl.gov> - 0.41.0-1
- Bump release to flux-sched v0.41.0

* Wed Nov 6 2024 James Corbett <corbett8@llnl.gov> - 0.40.0-1
- Bump release to flux-sched v0.40.0

* Tue Oct 1 2024 James Corbett <corbett8@llnl.gov> - 0.39.0-1
- Bump release to flux-sched v0.39.0

* Wed Sep 4 2024 James Corbett <corbett8@llnl.gov> - 0.38.0-1
- Bump release to flux-sched v0.38.0
- Increase gcc-toolset requirement to 12

* Tue Aug 13 2024 James Corbett <corbett8@llnl.gov> - 0.37.0-1
- Bump release to flux-sched v0.37.0
- Increase flux-core version to v0.64.0

* Wed Jul 10 2024 James Corbett <corbett8@llnl.gov> - 0.36.1-1
- Bump release to flux-sched v0.36.1

* Thu Jul 4 2024 James Corbett <corbett8@llnl.gov> - 0.36.0-1
- Bump release to flux-sched v0.36.0

* Thu Jun 6 2024 Mark A. Grondona <mgrondona@llnl.gov> - 0.35.0-1
- Bump release to flux-sched v0.35.0
- Add -DCMAKE_BUILD_TYPE=RelWithDebInfo

* Wed May 8 2024 James Corbett <corbett8@llnl.gov> - 0.34.0-1
- Bump release to flux-sched v0.34.0

* Tue Apr 9 2024 James Corbett <corbett8@llnl.gov> - 0.33.1-1
- Bump release to flux-sched v0.33.1

* Mon Mar 4 2024 James Corbett <corbett8@llnl.gov> - 0.33.0-1
- Bump release to flux-sched v0.33.0
- Add reapi_cli.so to package

* Tue Jan 23 2024 Mark A. Grondona <mgrondona@llnl.gov> - 0.32.0-2
- add patch for issue #1129
- set PYTHON=/usr/bin/python3 to ensure we get system Python

* Tue Nov 7 2023 James Corbett <corbett8@llnl.gov> - 0.30.0-1
- Bump release to flux-sched v0.30.0
- Remove data-staging plugin

* Tue Oct 3 2023 James Corbett <corbett8@llnl.gov> - 0.29.0-1
- Bump release to flux-sched v0.29.0
- Update flux-core requires to v0.53.0

* Fri Mar 31 2023 James Corbett <corbett8@llnl.gov> - 0.27.0-1
- Bump release to flux-sched v0.27.0
- Update flux-core requires to v0.48.0

* Tue Feb 14 2023 Mark A. Grondona <mgrondona@llnl.gov> - 0.26.0-2
- Apply performance fixes from PR #1007

* Wed Feb  8 2023 Mark A. Grondona <mgrondona@llnl.gov> - 0.26.0-1
- Bump release to flux-sched v0.26.0
- Update flux-core requires to v0.47.0
