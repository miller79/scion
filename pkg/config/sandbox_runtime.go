// Copyright 2026 Google LLC
//
// Licensed under the Apache License, Version 2.0 (the "License");
// you may not use this file except in compliance with the License.
// You may obtain a copy of the License at
//
//     http://www.apache.org/licenses/LICENSE-2.0
//
// Unless required by applicable law or agreed to in writing, software
// distributed under the License is distributed on an "AS IS" BASIS,
// WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
// See the License for the specific language governing permissions and
// limitations under the License.

package config

import (
	"fmt"
	"regexp"
	"strconv"
	"strings"
)

// Sandbox kinds a profile's sandbox_runtime may declare. The kind, not the
// runtime name, decides which extra container flags Scion adds: those flags
// are only safe under the matching sandbox.
const (
	// SandboxKindGVisor is gVisor (runsc). The agent gets the capabilities an
	// inner Docker engine needs, an unconfined seccomp profile at the engine
	// level and an executable tmpfs for /var/lib/docker; all of that exists
	// only inside gVisor's user-space kernel, which applies its own seccomp
	// filter on the host. The runtime's binary must be runsc: Scion checks
	// the engine's runtime table before every start.
	SandboxKindGVisor = "gvisor"
	// SandboxKindSysbox is Sysbox (sysbox-runc). It needs no extra flags.
	SandboxKindSysbox = "sysbox"
)

// V1SandboxRuntime is profiles.<name>.sandbox_runtime.
type V1SandboxRuntime struct {
	// Name is the runtime name registered with the engine (daemon.json
	// "runtimes" key, e.g. "runsc-dind"); passed as --runtime.
	Name string `json:"name" yaml:"name" koanf:"name"`
	// Kind is the sandbox technology: "gvisor" or "sysbox".
	Kind string `json:"kind" yaml:"kind" koanf:"kind"`
	// DockerStorageSize is the size of the executable tmpfs mounted at
	// /var/lib/docker for gVisor (default "6g"). gVisor needs tmpfs as the
	// upper layer for an inner overlay filesystem. The tmpfs uses host memory
	// and counts against the agent's memory limit.
	DockerStorageSize string `json:"docker_storage_size,omitempty" yaml:"docker_storage_size,omitempty" koanf:"docker_storage_size"`
	// PidsLimit is the process and thread cap (docker run --pids-limit) for
	// agents under this profile; 0 means DefaultSandboxPidsLimit. A sandbox
	// runtime backs the agent's inner processes with host threads (gVisor's
	// sentry and gofer, the inner container engine and its containers), so
	// the 4096 cap normal agents get is too low: a burst of inner containers
	// reaches it and the whole sandbox dies. Normal agents keep 4096.
	PidsLimit int `json:"pids_limit,omitempty" yaml:"pids_limit,omitempty" koanf:"pids_limit"`
}

// DefaultSandboxPidsLimit is the process cap for sandbox-runtime agents when
// pids_limit is unset. Measured: eight inner containers started at once under
// gVisor peak at about 9,000 host threads.
const DefaultSandboxPidsLimit = 16384

// MinSandboxPidsLimit and MaxSandboxPidsLimit bound pids_limit. Below the
// minimum a sandbox cannot start its inner engine reliably; the maximum keeps
// one agent from claiming the host's whole process table (pid_max is 4194304
// on 64-bit Linux, and the kernel default is far lower).
const (
	MinSandboxPidsLimit = 1024
	MaxSandboxPidsLimit = 1048576
)

// DefaultSandboxDockerStorageSize is the gVisor /var/lib/docker tmpfs size
// when docker_storage_size is unset.
const DefaultSandboxDockerStorageSize = "6g"

var (
	sandboxRuntimeNameRE = regexp.MustCompile(`^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$`)
	sandboxTmpfsSizeRE   = regexp.MustCompile(`^[1-9][0-9]{0,5}[kmg]$`)
)

// Validate checks a sandbox_runtime block. It refuses the default runtime
// names, because the gVisor flags are dangerous under runc.
func (s *V1SandboxRuntime) Validate() error {
	if s == nil {
		return nil
	}
	if !sandboxRuntimeNameRE.MatchString(s.Name) {
		return fmt.Errorf("sandbox_runtime.name %q must be a registered runtime name (letters, digits, '.', '_', '-')", s.Name)
	}
	switch strings.ToLower(s.Name) {
	case "runc", "crun", "io.containerd.runc.v2", "io.containerd.runtime.v1.linux":
		return fmt.Errorf("sandbox_runtime.name %q is not a sandbox runtime", s.Name)
	}
	switch s.Kind {
	case SandboxKindGVisor:
		if s.DockerStorageSize != "" && !sandboxTmpfsSizeRE.MatchString(s.DockerStorageSize) {
			return fmt.Errorf("sandbox_runtime.docker_storage_size %q must be a size such as 6g or 4096m", s.DockerStorageSize)
		}
	case SandboxKindSysbox:
		if s.DockerStorageSize != "" {
			return fmt.Errorf("sandbox_runtime.docker_storage_size applies to kind %q only", SandboxKindGVisor)
		}
	default:
		return fmt.Errorf("sandbox_runtime.kind %q must be %q or %q", s.Kind, SandboxKindGVisor, SandboxKindSysbox)
	}
	if s.PidsLimit != 0 && (s.PidsLimit < MinSandboxPidsLimit || s.PidsLimit > MaxSandboxPidsLimit) {
		return fmt.Errorf("sandbox_runtime.pids_limit %d must be between %d and %d (or unset for %d)",
			s.PidsLimit, MinSandboxPidsLimit, MaxSandboxPidsLimit, DefaultSandboxPidsLimit)
	}
	return nil
}

// EffectivePidsLimit returns the process cap for agents under this sandbox
// profile: pids_limit, or DefaultSandboxPidsLimit when unset. It returns 0
// for a nil block (no sandbox: the caller keeps its normal-agent cap).
func (s *V1SandboxRuntime) EffectivePidsLimit() int {
	if s == nil {
		return 0
	}
	if s.PidsLimit > 0 {
		return s.PidsLimit
	}
	return DefaultSandboxPidsLimit
}

// StorageSize returns the gVisor tmpfs size, defaulted.
func (s *V1SandboxRuntime) StorageSize() string {
	if s == nil || s.DockerStorageSize == "" {
		return DefaultSandboxDockerStorageSize
	}
	return s.DockerStorageSize
}

// StorageSizeBytes returns the gVisor tmpfs size in bytes, as Docker reads a
// --tmpfs size= value (k, m and g are powers of 1024). It returns 0 for a
// value Validate refuses.
func (s *V1SandboxRuntime) StorageSizeBytes() int64 {
	v := s.StorageSize()
	if !sandboxTmpfsSizeRE.MatchString(v) {
		return 0
	}
	n, err := strconv.ParseInt(v[:len(v)-1], 10, 64)
	if err != nil {
		return 0
	}
	switch v[len(v)-1] {
	case 'k':
		return n << 10
	case 'm':
		return n << 20
	default:
		return n << 30
	}
}

// LoadProfileSandboxRuntime returns the sandbox_runtime of the named profile
// from the global settings file only (no project settings, Hub overlay or
// SCION_* environment), so nothing a project or requester controls can set
// it. It returns nil when the profile has none. An invalid block is an error,
// and the caller refuses the start.
func LoadProfileSandboxRuntime(profile string) (*V1SandboxRuntime, error) {
	if profile == "" {
		return nil, nil
	}
	vs, _, err := LoadGlobalSettings()
	if err != nil || vs == nil {
		if GlobalSettingsMentions("sandbox_runtime") {
			return nil, fmt.Errorf("the global settings file sets sandbox_runtime but cannot be loaded: %v", err)
		}
		return nil, nil
	}
	p, ok := vs.Profiles[profile]
	if !ok || p.SandboxRuntime == nil {
		return nil, nil
	}
	if err := p.SandboxRuntime.Validate(); err != nil {
		return nil, fmt.Errorf("profiles.%s.%w", profile, err)
	}
	s := *p.SandboxRuntime
	return &s, nil
}
