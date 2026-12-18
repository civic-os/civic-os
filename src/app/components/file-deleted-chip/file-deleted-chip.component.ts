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

import { ChangeDetectionStrategy, Component, computed, inject, input, signal } from '@angular/core';
import type { FileReference } from '../../interfaces/entity';
import { ContrastTextDirective } from '../../directives/contrast-text.directive';
import { TranslatePipe } from '../../pipes/translate.pipe';
import { LocaleService } from '../../services/locale.service';
import { TranslationService } from '../../services/translation.service';
import { HelpToggletipComponent } from '../help-toggletip/help-toggletip.component';

let nextId = 0;

/**
 * The "Deleted" chip for a file whose row stays after a delete (v0.97.0, issue #165).
 *
 * A badge plus a help toggletip; the toggletip shows, in the page, why the file was deleted (the
 * translated `file_deleted_reason` category name and description) and when, in the user's language.
 * The reason fields come from `public.files`, which translates them, so this component adds only the
 * chip and date strings.
 */
@Component({
  selector: 'app-file-deleted-chip',
  changeDetection: ChangeDetectionStrategy.OnPush,
  imports: [ContrastTextDirective, TranslatePipe, HelpToggletipComponent],
  host: { class: 'flex flex-col items-start gap-1' },
  template: `
    <span class="inline-flex items-center gap-1">
      <span appContrastText class="badge badge-sm badge-error" data-testid="file-deleted-chip">{{ 'file.deleted' | translate }}</span>
      <app-help-toggletip
        [text]="summary()"
        [subject]="subject()"
        [panelId]="panelId"
        [(open)]="open" />
    </span>
    <div [id]="panelId" data-testid="file-deleted-details"
      class="not-prose text-sm text-base-content/80 bg-base-200 rounded-box px-3 py-2 whitespace-pre-line"
      [hidden]="!open()">
      @if (file().deleted_reason) {
        <div class="font-semibold">{{ file().deleted_reason }}</div>
      }
      @if (file().deleted_reason_description) {
        <div>{{ file().deleted_reason_description }}</div>
      }
      @if (deletedOn()) {
        <div>{{ 'file.deleted_on' | translate:{ date: deletedOn() } }}</div>
      }
    </div>
  `,
})
export class FileDeletedChipComponent {
  private readonly locale = inject(LocaleService);
  private readonly translation = inject(TranslationService);

  /** The deleted file, as `public.files` returns it. */
  file = input.required<FileReference>();

  protected readonly panelId = `file-deleted-${++nextId}`;
  protected readonly open = signal(false);

  /** The deletion date in the user's language; empty when the date is missing or unreadable. */
  protected readonly deletedOn = computed(() => {
    const at = this.file().deleted_at;
    if (!at) return '';
    const date = new Date(at);
    if (isNaN(date.getTime())) return '';
    try {
      return new Intl.DateTimeFormat(this.locale.locale(), { dateStyle: 'medium' }).format(date);
    } catch {
      return date.toISOString().slice(0, 10);
    }
  });

  /** What the toggletip names: the file, else the generic "Deleted". */
  protected readonly subject = computed(() => {
    this.translation.version(); // re-read once the locale's strings load
    return this.file().file_name || this.translation.get('file.deleted');
  });

  /** The hover preview: reason, then date. */
  protected readonly summary = computed(() => {
    this.translation.version();
    const parts = [this.file().deleted_reason, this.file().deleted_reason_description].filter(Boolean) as string[];
    const on = this.deletedOn();
    if (on) parts.push(this.translation.get('file.deleted_on', { date: on }));
    return parts.length ? parts.join('\n') : this.translation.get('file.deleted');
  });
}
