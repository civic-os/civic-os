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

import { ComponentFixture, TestBed } from '@angular/core/testing';
import { provideZonelessChangeDetection } from '@angular/core';
import { FileDeletedChipComponent } from './file-deleted-chip.component';
import { provideTranslationTesting } from '../../testing/translation-testing';
import type { FileReference } from '../../interfaces/entity';

function deletedFile(overrides: Partial<FileReference> = {}): FileReference {
  return {
    id: 'f-1', entity_type: 'issues', entity_id: '1', file_name: 'consent.pdf', file_type: 'application/pdf',
    file_size: 100, s3_bucket: 'b', s3_key_prefix: '', s3_original_key: 'k', thumbnail_status: 'not_applicable',
    created_at: '2026-01-01T00:00:00Z', updated_at: '2026-01-01T00:00:00Z',
    deleted_at: '2026-12-01T12:00:00Z', deleted_reason_key: 'retention',
    deleted_reason: 'Retention period ended', deleted_reason_description: 'Deleted when its retention period ended.',
    ...overrides,
  };
}

describe('FileDeletedChipComponent', () => {
  let fixture: ComponentFixture<FileDeletedChipComponent>;

  beforeEach(async () => {
    await TestBed.configureTestingModule({
      imports: [FileDeletedChipComponent],
      providers: [provideZonelessChangeDetection(), provideTranslationTesting()],
    }).compileComponents();
    fixture = TestBed.createComponent(FileDeletedChipComponent);
  });

  const el = () => fixture.nativeElement as HTMLElement;

  it('shows a translated Deleted chip with contrast text', () => {
    fixture.componentRef.setInput('file', deletedFile());
    fixture.detectChanges();
    const chip = el().querySelector('[data-testid="file-deleted-chip"]') as HTMLElement;
    expect(chip.textContent?.trim()).toBe('Deleted');
    expect(chip.classList).toContain('badge-error');
  });

  it('keeps the reason hidden until the toggletip opens it', () => {
    fixture.componentRef.setInput('file', deletedFile());
    fixture.detectChanges();
    const details = el().querySelector('[data-testid="file-deleted-details"]') as HTMLElement;
    expect(details.hidden).toBe(true);
    (el().querySelector('app-help-toggletip button') as HTMLButtonElement).click();
    fixture.detectChanges();
    expect(details.hidden).toBe(false);
    expect(details.textContent).toContain('Retention period ended');
    expect(details.textContent).toContain('Deleted when its retention period ended.');
    expect(details.textContent).toContain('Deleted on');
  });

  it('names the panel the toggletip controls', () => {
    fixture.componentRef.setInput('file', deletedFile());
    fixture.detectChanges();
    const details = el().querySelector('[data-testid="file-deleted-details"]') as HTMLElement;
    const button = el().querySelector('app-help-toggletip button') as HTMLButtonElement;
    expect(button.getAttribute('aria-controls')).toBe(details.id);
  });

  it('shows only the date when there is no reason', () => {
    fixture.componentRef.setInput('file', deletedFile({ deleted_reason: null, deleted_reason_description: null }));
    fixture.detectChanges();
    const details = el().querySelector('[data-testid="file-deleted-details"]') as HTMLElement;
    expect(details.querySelectorAll('div').length).toBe(1);
    expect(details.textContent).toContain('Deleted on');
  });

  it('leaves the date out when it cannot be read', () => {
    fixture.componentRef.setInput('file', deletedFile({ deleted_at: 'not a date', deleted_reason: null, deleted_reason_description: null }));
    fixture.detectChanges();
    const details = el().querySelector('[data-testid="file-deleted-details"]') as HTMLElement;
    expect(details.textContent?.trim()).toBe('');
  });
});
