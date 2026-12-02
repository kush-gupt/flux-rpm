Name:    flux-accounting
Version: 0.64.0
Release: 1%{?dist}
Summary: Bank/Accounting Interface for the Flux Resource Manager
License: LGPL-3.0-only
URL:     https://github.com/flux-framework/flux-accounting
Source0: %{url}/releases/download/v%{version}/%{name}-%{version}.tar.gz

%global flux_core_minver 0.81.0

BuildRequires: pkgconfig(jansson) >= 2.10
BuildRequires: pkgconfig(sqlite3) >= 3.6.0
BuildRequires: pkgconfig(systemd)
BuildRequires: python3-devel >= 3.6
BuildRequires: python3-sphinx >= 1.6.7
BuildRequires: python3-sphinx_rtd_theme
BuildRequires: python3-docutils >= 0.11.0
BuildRequires: pkgconfig(flux-core) >= %{flux_core_minver}

BuildRequires: autoconf
BuildRequires: automake
BuildRequires: libtool
BuildRequires: make
BuildRequires: gcc
BuildRequires: gcc-c++

# for _unitdir
BuildRequires: systemd-rpm-macros

# Required for en_US.UTF-8 locale during documentation build
BuildRequires: glibc-langpack-en

Requires: flux-core >= %{flux_core_minver}

%description
Flux Framework is a suite of projects, tools and libraries which may
be used to build site-custom resource managers at High Performance
Computing sites.

flux-accounting manages user/bank accounts and calculates and updates
job priorities, job usage values, and fairshare values. It consists of
a SQLite database and a set of libraries and front-end services to
interact with this database.

%prep
%autosetup -n %{name}-%{version} -p1

%build
export LC_ALL=en_US.UTF-8

%configure \
    --with-systemdsystemunitdir=%{_unitdir} \
    --disable-static

%make_build

%install
%make_install

# Remove libtool archives
find %{buildroot} -name '*.la' -delete

# Remove shebangs from non-executable Python modules to fix rpmlint errors
find %{buildroot}%{python3_sitearch}/fluxacct -name '*.py' -type f ! -perm /111 \
    -exec sed -i '1{/^#!/d}' {} \;

# Python subcommand permissions - flux requires .py files to be executable
# (checked via access(path, R_OK|X_OK) in exec_subcommand_py)
# These files are run through `flux python` wrapper, not directly.
find %{buildroot}%{_libexecdir}/flux/cmd -name '*.py' -exec chmod 755 {} \;

%check
# Tests cannot run in mock/koji build environments because:
#   - t0000-sharness.t (sharness framework self-test) fails due to output
#     format differences in sub-tests run within isolated environments
#   - All other tests require a running flux broker instance with the
#     mf_priority plugin loaded, which isn't available in mock/koji builds
:

%ldconfig_scriptlets

%post
%systemd_post flux-accounting.service

%preun
%systemd_preun flux-accounting.service

%postun
%systemd_postun_with_restart flux-accounting.service

%files
%license LICENSE
%doc README.md NEWS.md

# Python fluxacct package (uses sitearch due to native extensions)
%{python3_sitearch}/fluxacct

# job-manager plugins
%{_libdir}/flux/job-manager/plugins/mf_priority.so
%{_libdir}/flux/job-manager/plugins/resource_quotas.so

# fluxacct namespace package in flux python dir
%{_libdir}/flux/python%{python3_version}/fluxacct

# commands + other executables
%{_libexecdir}/flux/cmd/flux-account.py
%{_libexecdir}/flux/cmd/flux-account-update-fshare
%{_libexecdir}/flux/cmd/flux-account-priority-update.py
%{_libexecdir}/flux/cmd/flux-account-update-db.py
%{_libexecdir}/flux/cmd/flux-account-service.py
%{_libexecdir}/flux/cmd/flux-account-fetch-job-records.py
%{_libexecdir}/flux/cmd/flux-account-update-usage.py
%{_libexecdir}/flux/cmd/flux-account-fairshare-emulate.py
%{_libexecdir}/flux/cmd/flux-account-rebuild-project-usage.py

# rc hook: executable script, so intentionally not %%config (rpmlint
# executable-marked-as-config-file; stale local edits would break priority
# updates on upgrade)
# rpmlint filters:
#   non-conffile-in-etc /etc/flux/rc1.d/01-flux-account-priority-update
%{_sysconfdir}/flux/rc1.d/01-flux-account-priority-update

# systemd unit file
%{_unitdir}/flux-accounting.service

# manpages
%{_mandir}/man1/*.1*
%{_mandir}/man5/*.5*

# bash completion drop-in (new in 0.64.0)
%{_datadir}/flux/bash-completion/account

%changelog
* Wed Dec 02 2026 github-actions[bot] <github-actions[bot]@users.noreply.github.com> - 0.64.0-1
- Update to v0.64.0
- Package new bash completion drop-in (etc/bash-completion/account)

* Wed Nov 04 2026 github-actions[bot] <github-actions[bot]@users.noreply.github.com> - 0.63.0-1
- Update to v0.63.0
- job usage: add a "continuous" usage decay mode
- cmd: add new estimate-priority command
- view-usage-report: add byjobname grouping
- Fix: plugin: remove max_nodes_per_assoc as dependency
- Fix: plugin: fix queue priority bug, separate queue validation from queue priority access
- Fix: usage: don't double-count past usage in period 0

* Thu Oct 08 2026 github-actions[bot] <github-actions[bot]@users.noreply.github.com> - 0.62.0-1
- Update to v0.62.0
- edit-all-users: add --[add|delete]-queue optional arguments
- update-usage: aggregate project usage during a usage update
- resource-quotas: config and enforcement
- usage: abstract usage calculation into classes
- Fix: edit-config: make usage-bin reconfiguration atomic
- Fix: bindings: reorganize Python accounting module
- Fix: plugin: prepare checks for limits that span associations
- Package flux-account-rebuild-project-usage.py (new upstream command)

* Wed Sep 02 2026 github-actions[bot] <github-actions[bot]@users.noreply.github.com> - 0.61.0-1
- Update to v0.61.0
- database: add new max-[nodes|cores] per-queue option
- feat: toml config for accounting
- plugin: Resource quota for flux accounting
- edit-all-users: add --[add|delete]-queue optional arguments
- Fix: edit-queue: default to None instead of INTEGER_MAX
- Fix: plugin: reuse load_* () functions in RPC handlers
- Fix: update-db: improve efficiency of updates with large databases
- Package resource_quotas.so (new upstream plugin)
- Package man5 pages

* Thu Aug 06 2026 github-actions[bot] <github-actions[bot]@users.noreply.github.com> - 0.60.0-1
- Update to v0.60.0
- plugin: add option to toggle rejecting unknown queues during job validation
- commands: add fair-share emulator
- export-db: add -F/--fairshare-emulate option
- Fix: update-db: add logging infrastructure
- Fix: edit-config: remove confirmation prompt
- Fix: update-db: improve update_columns(), add more logging during database update

* Sat Aug 01 2026 Cursor Agent <cursoragent@cursor.com> - 0.59.1-2
- Install the rc1.d priority-update hook as a regular file instead of
  %%config (executable scripts must not be config files)

* Tue Jul 28 2026 github-actions[bot] <github-actions[bot]@users.noreply.github.com> - 0.59.1-1
- Update to v0.59.1
- add new bank-info command for viewing normalized shares, usage on a cluster
- JobRecord: add ncores, ngpus properties
- job usage: extend usage calculation to consider cores, GPUs
- Fix: update-db: miscellaneous fixes to improve migration to new job usage table

* Fri Jul 10 2026 github-actions[bot] <github-actions[bot]@users.noreply.github.com> - 0.59.0-1
- Update to v0.59.0
- add bindings, commands for interacting with config_table
- database: add new table to store job usage factors
- job usage: use new table for usage calculation, decay
- job usage: add reconfiguration support
- edit-user: add incremental queue management to command
- Fix: user_subcommands: don't catch and re-raise ValueError for
  validate_queue(), validate_project()

* Mon Jun 15 2026 github-actions[bot] <github-actions[bot]@users.noreply.github.com> - 0.58.0-1
- Update to v0.58.0
- view-bank: add active column, optional argument to filter for only active users
- database: add new per-queue property for max resources in SCHED state
- Fix: view-job-records: add dynamic width sizing for columns
- Fix: python: use INTEGER_MAX in bindings in place of raw value

* Thu May 28 2026 Kush Gupta <kugupta@redhat.com> - 0.57.2-1
- Update to v0.57.2
- Align python3-devel requirement (>= 3.6) with flux-core and flux-sched
- Drop py-compile-python312.patch (fixed upstream)

* Fri Mar 13 2026 Sam Maloney <s.maloney@fz-juelich.de> - 0.56.0-2
- Clean up requirements and dependency versions
- Package new changelog (NEWS.md) and LICENSE files

* Wed Mar 11 2026 Kush Gupta <kugupta@redhat.com> - 0.56.0-1
- Update to v0.56.0
- New clear-usage command, decay factor fix, minor plugin improvements

* Sun Jan 11 2026 Kushal Gupta <kugupta@redhat.com> - 0.55.0-1
- Initial Fedora package based on upstream v0.55.0
