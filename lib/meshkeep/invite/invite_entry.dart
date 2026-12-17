// Meshkeep: the entry into invite creation from the channels screen.

import 'package:flutter/material.dart';

import '../bridge/api/rng.dart';
import '../engine/clock.dart';
import 'invite_form.dart';

/// Opens the new-invite form. The form offers reissuing an existing invite.
Future<void> openMeshkeepCreateInvite(BuildContext context) =>
    Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) =>
            InviteFormScreen(clock: SystemEngineClock(), rng: MkRng.os()),
      ),
    );
