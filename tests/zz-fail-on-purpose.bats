#!/usr/bin/env bats
# Fails on purpose, to show that a failing test turns the required check red (tpl-084). Never merge this.

@test "fails on purpose" {
    false
}
