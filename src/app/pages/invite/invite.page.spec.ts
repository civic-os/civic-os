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

import { TestBed } from '@angular/core/testing';
import { provideZonelessChangeDetection, signal, WritableSignal } from '@angular/core';
import { ActivatedRoute, convertToParamMap, provideRouter } from '@angular/router';
import { Subject, of, throwError } from 'rxjs';
import { InvitePage } from './invite.page';
import { AuthService } from '../../services/auth.service';
import { DataService } from '../../services/data.service';
import { ProfileService } from '../../services/profile.service';
import { TranslationService } from '../../services/translation.service';

describe('InvitePage', () => {
  let authenticated: WritableSignal<boolean>;
  let userRefreshed: WritableSignal<boolean>;
  let auth: { authenticated: WritableSignal<boolean>; userRefreshed: WritableSignal<boolean>; loginWithRedirect: ReturnType<typeof vi.fn> };
  let data: { callRpc: ReturnType<typeof vi.fn> };
  let profile: { invalidateCache: ReturnType<typeof vi.fn> };

  function create(token = 'tok-123') {
    TestBed.configureTestingModule({
      imports: [InvitePage],
      providers: [
        provideZonelessChangeDetection(),
        provideRouter([]),
        { provide: AuthService, useValue: auth },
        { provide: DataService, useValue: data },
        { provide: ProfileService, useValue: profile },
        { provide: TranslationService, useValue: { get: (key: string) => key, version: () => 0 } },
        { provide: ActivatedRoute, useValue: { snapshot: { paramMap: convertToParamMap({ token }) } } },
      ],
    });
    const fixture = TestBed.createComponent(InvitePage);
    fixture.detectChanges();
    return fixture;
  }

  beforeEach(() => {
    authenticated = signal(false);
    userRefreshed = signal(false);
    auth = { authenticated, userRefreshed, loginWithRedirect: vi.fn() };
    data = { callRpc: vi.fn() };
    profile = { invalidateCache: vi.fn() };
  });

  it('offers Continue to the sign-in page, returning to the invitation, when signed out', () => {
    const fixture = create('a b');
    const page = fixture.componentInstance;
    expect(page.state()).toBe('signed_out');
    expect(data.callRpc).not.toHaveBeenCalled();

    const buttons = fixture.nativeElement.querySelectorAll('button');
    expect(buttons.length).toBe(1);
    expect(buttons[0].textContent.trim()).toBe('invite.continue');
    buttons[0].click();
    expect(auth.loginWithRedirect).toHaveBeenCalledWith(window.location.origin + '/invite/a%20b');
  });

  it('waits for the sign-in refresh before accepting', async () => {
    authenticated.set(true);
    data.callRpc.mockReturnValue(of({ success: true, status: 'accepted' }));
    const fixture = create();
    await fixture.whenStable();
    expect(fixture.componentInstance.state()).toBe('working');
    expect(data.callRpc).not.toHaveBeenCalled();

    userRefreshed.set(true);
    await fixture.whenStable();
    expect(data.callRpc).toHaveBeenCalledWith('accept_record_invitation', { p_token: 'tok-123' });
    expect(fixture.componentInstance.state()).toBe('accepted');
    expect(profile.invalidateCache).toHaveBeenCalled();
  });

  it('accepts once even when the auth signals change again', async () => {
    authenticated.set(true);
    userRefreshed.set(true);
    const pending = new Subject<unknown>();
    data.callRpc.mockReturnValue(pending);
    const fixture = create();
    await fixture.whenStable();
    userRefreshed.set(false);
    await fixture.whenStable();
    userRefreshed.set(true);
    await fixture.whenStable();
    expect(data.callRpc).toHaveBeenCalledTimes(1);
  });

  it.each(['invalid', 'already_used', 'expired', 'canceled', 'not_found', 'already_linked', 'account_has_record'])(
    'shows the %s refusal',
    async (status) => {
      authenticated.set(true);
      userRefreshed.set(true);
      data.callRpc.mockReturnValue(of({ success: false, status }));
      const fixture = create();
      await fixture.whenStable();
      fixture.detectChanges();
      expect(fixture.componentInstance.state()).toBe(status);
      expect(fixture.nativeElement.querySelector('[role="alert"]').textContent).toContain('invite.' + status);
      expect(profile.invalidateCache).not.toHaveBeenCalled();
    });

  it('shows an error with a retry for an unknown status or a failed request', async () => {
    authenticated.set(true);
    userRefreshed.set(true);
    data.callRpc.mockReturnValueOnce(of({ success: false, status: 'mystery' }));
    const fixture = create();
    await fixture.whenStable();
    expect(fixture.componentInstance.state()).toBe('error');

    data.callRpc.mockReturnValueOnce(throwError(() => new Error('offline')));
    fixture.componentInstance.retry();
    expect(fixture.componentInstance.state()).toBe('error');

    data.callRpc.mockReturnValueOnce(of({ success: true, status: 'accepted' }));
    fixture.componentInstance.retry();
    expect(fixture.componentInstance.state()).toBe('accepted');
    expect(data.callRpc).toHaveBeenCalledTimes(3);
  });
});
