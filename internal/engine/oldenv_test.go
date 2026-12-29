package engine

import (
	"reflect"
	"testing"
)

func TestOldEnv(t *testing.T) {
	add, old := OldEnv([]string{"TZ_RTK_BRIEF=1", "TZ_MAS_READY=0", "RIGZ_MAS_READY=1", "TZ_NOT_A_SETTING=x", "TZ=Europe/Berlin"})
	if !reflect.DeepEqual(add, []string{"RIGZ_RTK_BRIEF=1"}) {
		t.Errorf("add = %v, want only RIGZ_RTK_BRIEF=1: a new name that is set wins, and an unknown name is left", add)
	}
	if !reflect.DeepEqual(old, []string{"TZ_RTK_BRIEF"}) {
		t.Errorf("old = %v", old)
	}
	if add, old := OldEnv([]string{"PATH=/bin"}); add != nil || old != nil {
		t.Errorf("an environment without old names gave %v %v", add, old)
	}
}
