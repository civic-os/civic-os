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

import { Component, input, computed, signal, inject, ChangeDetectionStrategy } from '@angular/core';
import { PaymentValue } from '../../interfaces/entity';
import { ContrastTextDirective } from '../../directives/contrast-text.directive';
import { HelpToggletipComponent } from '../help-toggletip/help-toggletip.component';
import { TranslatePipe } from '../../pipes/translate.pipe';
import { TranslationService } from '../../services/translation.service';
import { LocaleService } from '../../services/locale.service';

let nextPanelId = 0;

/**
 * PaymentBadgeComponent - Displays payment status as a colored badge
 *
 * Renders a DaisyUI badge with:
 * - Color based on status (success/warning/error/ghost)
 * - Material icon representing status
 * - Payment display name or "No payment"
 * - A "Refund failed" marker when the latest refund failed (v0.93.0)
 * - With `details`, a help toggletip whose panel gives the refund breakdown and the latest
 *   refund's error. Containers that are themselves clickable (list rows, widgets) leave
 *   `details` off, so no button nests inside a link; the marker still shows there.
 *
 * Used by both DisplayPropertyComponent and EditPropertyComponent for consistent payment display.
 */
@Component({
  selector: 'app-payment-badge',
  standalone: true,
  imports: [ContrastTextDirective, HelpToggletipComponent, TranslatePipe],
  templateUrl: './payment-badge.component.html',
  styleUrl: './payment-badge.component.css',
  changeDetection: ChangeDetectionStrategy.OnPush
})
export class PaymentBadgeComponent {
  private translation = inject(TranslationService);
  private localeService = inject(LocaleService);

  // Payment data from payments.transactions view (embedded in entity data)
  payment = input<PaymentValue | null>();
  /** Offer the breakdown and refund error through a toggletip (never inside a clickable container). */
  details = input<boolean>(false);

  readonly detailsOpen = signal(false);
  readonly panelId = `payment-details-${nextPanelId++}`;

  /** Whether the latest refund failed (a later successful refund clears it). */
  refundFailed = computed(() => this.payment()?.last_refund_failed === true);

  private format(amount: number, currency: string): string {
    try {
      return new Intl.NumberFormat(this.localeService.locale(), { style: 'currency', currency }).format(amount);
    } catch {
      return `${amount} ${currency}`;
    }
  }

  /**
   * The breakdown and error shown in the toggletip's panel, one sentence per line:
   * "Refunded $X of $Y; $Z still charged." (partial) or "Fully refunded $X." (full),
   * "Made in N refunds." for several, and "The latest refund failed: <error>" when the
   * caller may read the error (payment_refunds:read). Empty when there is nothing to add.
   */
  detailText = computed(() => {
    const p = this.payment();
    if (!p) return '';
    this.translation.version();
    const lines: string[] = [];
    const status = p.effective_status;
    if (status === 'refunded' || status === 'partially_refunded') {
      const amount = this.format(p.amount, p.currency);
      if (status === 'partially_refunded') {
        lines.push(this.translation.get('payment.badge.partial_detail', {
          refunded: this.format(p.total_refunded, p.currency),
          amount,
          net: this.format(p.amount - p.total_refunded, p.currency),
        }));
      } else {
        lines.push(this.translation.get('payment.badge.full_detail', { amount }));
      }
      if (p.refund_count > 1) {
        lines.push(this.translation.get('payment.badge.refund_count', { count: p.refund_count }));
      }
    }
    if (this.refundFailed() && p.last_refund_error) {
      lines.push(this.translation.get('payment.badge.refund_error', { error: p.last_refund_error }));
    }
    return lines.join('\n');
  });

  /** Whether to offer the toggletip. */
  hasDetails = computed(() => this.details() && this.detailText() !== '');

  /**
   * Display text for the badge
   * Overrides display_name for refund statuses to show accurate state
   * Shows NET amount for partial refunds (what's actually charged)
   */
  displayText = computed(() => {
    const p = this.payment();
    this.translation.version();
    if (!p) return this.translation.get('payment.badge.none');

    switch (p.effective_status) {
      case 'refunded':
        // Full refund - no amount charged
        return this.translation.get('payment.badge.refunded');
      case 'partially_refunded':
        // Partial refund - show net amount (what's still charged)
        return this.translation.get('payment.badge.partial_refund', {
          amount: this.format(p.amount - p.total_refunded, p.currency),
        });
      case 'refund_pending':
        return this.translation.get('payment.badge.refund_pending');
      default:
        // Use the database-generated display_name for other statuses
        return p.display_name || this.translation.get('payment.badge.none');
    }
  });
}
