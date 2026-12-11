// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

//go:build tools

// Package enginebind is where make engine-mobile binds the engine the app links, the published
// github.com/outwright/outwright-engine at the version go.mod pins: the version each release of
// the app was built and tested with, written into go.mod and go.sum when it is released.
package enginebind

import (
	// The engine as the phone links it, bound into Engine.xcframework.
	_ "github.com/outwright/outwright-engine/mobile/app"
	// What the open daemon and CLI the Mac app carries are built from (make daemon-open).
	_ "github.com/outwright/outwright-engine/client/cli"
	_ "github.com/outwright/outwright-engine/compose"
	_ "github.com/outwright/outwright-engine/platform/darwin"
	// gomobile's bind package, kept in go.mod at the version the engine pins.
	_ "golang.org/x/mobile/bind"
)
