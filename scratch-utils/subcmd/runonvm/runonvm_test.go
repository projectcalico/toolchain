// Copyright (c) 2026 Tigera, Inc. All rights reserved.

package runonvm

import (
	"context"
	"errors"
	"testing"
)

func TestSplitPair(t *testing.T) {
	for _, tc := range []struct {
		in   string
		a, b string
		ok   bool
	}{
		{"local:remote", "local", "remote", true},
		{"/a/b:/c/d", "/a/b", "/c/d", true},
		// Splits on the FIRST colon, so a remote path may contain one.
		{"VAR:/tmp/x:y", "VAR", "/tmp/x:y", true},
		{"", "", "", false},
		{"nocolon", "", "", false},
	} {
		a, b, ok := splitPair(tc.in)
		if a != tc.a || b != tc.b || ok != tc.ok {
			t.Errorf("splitPair(%q) = (%q, %q, %v), want (%q, %q, %v)",
				tc.in, a, b, ok, tc.a, tc.b, tc.ok)
		}
	}
}

// fakeChecker answers Preempted from a script of replies, one per call.
type fakeChecker struct {
	replies []bool
	calls   int
	deletes int
}

func (checker *fakeChecker) Delete(ctx context.Context, zone, name string) error {
	checker.deletes++
	return nil
}

func (checker *fakeChecker) Preempted(ctx context.Context, zone string, id uint64) (bool, error) {
	reply := false
	if checker.calls < len(checker.replies) {
		reply = checker.replies[checker.calls]
	}
	checker.calls++
	return reply, nil
}

func TestExitStatus(t *testing.T) {
	preemptionWait = 0
	lost := errors.New("session lost")
	for _, tc := range []struct {
		name      string
		code      int
		runErr    error
		replies   []bool
		want      int
		wantCalls int
	}{
		{"a pass is not looked into", 0, nil, nil, 0, 0},
		{"a failing script keeps its status", 3, nil, []bool{false}, 3, 1},
		{"a script killed by a preemption", 143, nil, []bool{true}, PreemptedExitCode, 1},
		{"a lost session on a live machine", 0, lost, nil, 1, preemptionChecks},
		{"a lost session whose preemption is logged late", 0, lost, []bool{false, true}, PreemptedExitCode, 2},
	} {
		t.Run(tc.name, func(t *testing.T) {
			checker := &fakeChecker{replies: tc.replies}
			if got := exitStatus(context.Background(), checker, "z", "vm", 1, tc.code, tc.runErr); got != tc.want {
				t.Errorf("exitStatus = %d, want %d", got, tc.want)
			}
			if checker.calls != tc.wantCalls {
				t.Errorf("Preempted called %d times, want %d", checker.calls, tc.wantCalls)
			}
			// Only a preempted machine is deleted, so a rerun can take its name.
			if wantDeletes := map[bool]int{true: 1, false: 0}[tc.want == PreemptedExitCode]; checker.deletes != wantDeletes {
				t.Errorf("Delete called %d times, want %d", checker.deletes, wantDeletes)
			}
		})
	}
}

// A stopped step always fails, and is never taken for a preemption to rerun.
func TestExitStatusOfAStoppedStep(t *testing.T) {
	ctx, cancel := context.WithCancel(context.Background())
	cancel()
	for _, tc := range []struct {
		name   string
		code   int
		runErr error
		want   int
	}{
		{"a trap that exits 0", 0, nil, 143},
		{"a script's own failure", 3, nil, 3},
		{"a lost session", 0, errors.New("session lost"), 1},
	} {
		t.Run(tc.name, func(t *testing.T) {
			checker := &fakeChecker{replies: []bool{true}}
			if got := exitStatus(ctx, checker, "z", "vm", 1, tc.code, tc.runErr); got != tc.want {
				t.Errorf("exitStatus = %d, want %d", got, tc.want)
			}
			if checker.calls != 0 {
				t.Errorf("Preempted called %d times, want 0", checker.calls)
			}
		})
	}
}
