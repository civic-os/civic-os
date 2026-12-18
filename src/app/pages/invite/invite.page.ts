/**
 * Copyright (C) 2023-2026 Civic OS, L3C
 *
 * This program is free software: you can redistribute it and/or modify
 * it under the terms of the GNU Affero General Public License as published
 * by the Free Software Foundation, either version 3 of the License, or
 * (at your option) any later version.
 *
 * This program is distributed in the hope that it will be useful,
 * but WITHOUT ANY WARRANTY; without even the implied warranty of
 * MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
 * GNU Affero General Public License for more details.
 *
 * You should have received a copy of the GNU Affero General Public License
 * along with this program.  If not, see <https://www.gnu.org/licenses/>.
 */

import { ChangeDetectionStrategy, Component, DestroyRef, effect, inject, signal, untracked } from '@angular/core';
import { ActivatedRoute, RouterLink } from '@angular/router';
import { Subscription } from 'rxjs';
import { AuthService } from '../../services/auth.service';
import { DataService } from '../../services/data.service';
import { ProfileService } from '../../services/profile.service';
import { TranslatePipe } from '../../pipes/translate.pipe';

/** Statuses accept_record_invitation() returns, plus the page's own states. */
export type InviteState =
  | 'signed_out'
  | 'working'
  | 'accepted'
  | 'invalid'
  | 'already_used'
  | 'expired'
  | 'canceled'
  | 'not_found'
  | 'already_linked'
  | 'account_has_record'
  | 'error';

const KNOWN_REFUSALS: ReadonlySet<string> = new Set([
  'invalid', 'already_used', 'expired', 'canceled', 'not_found', 'already_linked', 'account_has_record',
]);

/**
 * Accepts a record invitation (`/invite/:token`, the link in the
 * `record_invitation` email). Signed out, it offers sign-in and registration,
 * both returning here; signed in, it waits for the sign-in refresh (which
 * creates the user row the link points at) and calls
 * `accept_record_invitation()` once.
 */
@Component({
  selector: 'app-invite',
  changeDetection: ChangeDetectionStrategy.OnPush,
  imports: [RouterLink, TranslatePipe],
  templateUrl: './invite.page.html',
})
export class InvitePage {
  private route = inject(ActivatedRoute);
  private auth = inject(AuthService);
  private data = inject(DataService);
  private profile = inject(ProfileService);

  private readonly token = this.route.snapshot.paramMap.get('token') ?? '';
  private request?: Subscription;

  readonly state = signal<InviteState>('signed_out');

  constructor() {
    inject(DestroyRef).onDestroy(() => this.request?.unsubscribe());

    effect(() => {
      if (!this.auth.authenticated()) {
        this.state.set('signed_out');
        return;
      }
      // The refresh links a record by verified email and creates the user row,
      // so accepting before it returns could refuse a valid invitation.
      if (!this.auth.userRefreshed()) {
        this.state.set('working');
        return;
      }
      untracked(() => {
        if (!this.request) {
          this.accept();
        }
      });
    });
  }

  signIn(): void {
    this.auth.loginWithRedirect(this.returnUrl());
  }

  register(): void {
    this.auth.register(this.returnUrl());
  }

  retry(): void {
    this.accept();
  }

  private accept(): void {
    this.request?.unsubscribe();
    this.state.set('working');
    this.request = this.data.callRpc('accept_record_invitation', { p_token: this.token }).subscribe({
      next: (result: { success?: boolean; status?: string } | null) => {
        if (result?.success) {
          this.profile.invalidateCache();
          this.state.set('accepted');
        } else if (result?.status && KNOWN_REFUSALS.has(result.status)) {
          this.state.set(result.status as InviteState);
        } else {
          this.state.set('error');
        }
      },
      error: () => this.state.set('error'),
    });
  }

  private returnUrl(): string {
    return window.location.origin + '/invite/' + encodeURIComponent(this.token);
  }
}
