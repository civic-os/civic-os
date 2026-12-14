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

import {
  Component,
  Input,
  Output,
  EventEmitter,
  signal,
  computed,
  inject,
  OnChanges,
  SimpleChanges,
  ChangeDetectionStrategy,
  ViewChild,
  ElementRef,
  DestroyRef
} from '@angular/core';
import { takeUntilDestroyed } from '@angular/core/rxjs-interop';
import { RouterLink } from '@angular/router';

import { FormBuilder, FormGroup, FormsModule, ReactiveFormsModule, Validators } from '@angular/forms';
import { SchemaService } from '../../services/schema.service';
import { RecurringService, CreateSeriesParams } from '../../services/recurring.service';
import { SchemaEntityTable, SchemaEntityProperty, CreateSeriesResult, SeriesConflict } from '../../interfaces/entity';
import { RecurringScheduleFormComponent, RecurringScheduleValue } from '../recurring-schedule-form/recurring-schedule-form.component';
import { EditPropertyComponent } from '../edit-property/edit-property.component';
import { CosModalComponent } from '../cos-modal/cos-modal.component';
import { TranslatePipe } from '../../pipes/translate.pipe';
import { LocaleService } from '../../services/locale.service';
import { ContrastTextDirective } from '../../directives/contrast-text.directive';
import { catchError, of, map, Subscription } from 'rxjs';
import { RecurrenceError, ValueTransformError, expandRecurrence } from '@civic-os/core';
import { BROWSER_TIME_ZONE } from '../../sdk/time-zone';
import { templateProperties, templateValidators, templateValuesForApi } from '../../utils/series-template';

/**
 * Create Series Wizard Component
 *
 * Multi-step wizard for creating new recurring series from the admin page.
 * Steps:
 * 1. Series Info - Name, description, color, entity type
 * 2. Entity Template - Configure default values for generated entities
 * 3. Schedule - RRULE pattern, start time, duration
 * 4. Preview & Create - Dates, the entity's conflict check (v0.92.0) and confirmation
 *
 * Usage:
 * ```html
 * <app-create-series-wizard
 *   [isOpen]="showWizard"
 *   [availableEntities]="recurringEntities"
 *   (created)="onSeriesCreated($event)"
 *   (cancel)="closeWizard()"
 * ></app-create-series-wizard>
 * ```
 *
 * Added in v0.19.0.
 */
@Component({
  selector: 'app-create-series-wizard',
  standalone: true,
  imports: [
    FormsModule,
    ReactiveFormsModule,
    RecurringScheduleFormComponent,
    EditPropertyComponent,
    CosModalComponent,
    TranslatePipe,
    RouterLink,
    ContrastTextDirective
],
  changeDetection: ChangeDetectionStrategy.OnPush,
  template: `
    <cos-modal [isOpen]="isOpen" (closed)="onCancel()" size="xl" [closeOnBackdrop]="!creating()" [label]="'a11y.create_recurring_series' | translate">
      <!-- Header with Steps -->
      <div class="flex items-center justify-between mb-6">
        <h3 class="font-bold text-lg">{{ 'a11y.create_recurring_series' | translate }}</h3>
        <button type="button" class="btn btn-ghost btn-sm btn-circle" (click)="onCancel()" [disabled]="creating()" [attr.aria-label]="'action.close' | translate">
          <span class="material-symbols-outlined" aria-hidden="true">close</span>
        </button>
      </div>

          <!-- Step Indicator -->
          <ul class="steps steps-horizontal w-full mb-6 text-xs">
            @for (s of steps; track s.id; let i = $index) {
              <li
                class="step"
                [class.step-primary]="currentStep() >= i + 1"
              >
                <span class="hidden sm:inline">{{ s.title | translate }}</span>
                <span class="sm:hidden">{{ s.short | translate }}</span>
              </li>
            }
          </ul>

          <!-- Step Content -->
          <div class="flex-1 overflow-y-auto" #stepContent>
            <!-- Step 1: Series Info -->
            @if (currentStep() === 1) {
              <form [formGroup]="infoForm" class="space-y-4">
                <div class="form-control">
                  <label class="label" [for]="uid + '-entity-type'">
                    <span class="label-text font-medium">{{ 'series.entity_type' | translate }} *</span>
                  </label>
                  <select
                    class="select select-bordered w-full"
                    [id]="uid + '-entity-type'"
                    formControlName="entity_table"
                    (change)="onEntityTypeChange()"
                  >
                    <option value="">{{ 'series.select_entity_type' | translate }}</option>
                    @for (entity of availableEntities; track entity.table_name) {
                      <option [value]="entity.table_name">{{ entity.display_name }}</option>
                    }
                  </select>
                  @if (availableEntities.length === 0) {
                    <p class="text-sm text-warning mt-1">
                      {{ 'series.no_recurring_entities' | translate }}
                    </p>
                  }
                </div>

                <div class="form-control">
                  <label class="label" [for]="uid + '-series-name'">
                    <span class="label-text font-medium">{{ 'series.name' | translate }} *</span>
                  </label>
                  <input
                    type="text"
                    [id]="uid + '-series-name'"
                    class="input input-bordered w-full"
                    formControlName="display_name"
                    [placeholder]="'series.name_placeholder' | translate"
                  />
                </div>

                <div class="form-control">
                  <label class="label" [for]="uid + '-description'">
                    <span class="label-text">{{ 'series.description' | translate }}</span>
                  </label>
                  <textarea
                    class="textarea textarea-bordered w-full"
                    [id]="uid + '-description'"
                    rows="3"
                    formControlName="description"
                    [placeholder]="'series.description_placeholder' | translate"
                  ></textarea>
                </div>

                <div class="form-control">
                  <label class="label" [for]="uid + '-color'">
                    <span class="label-text">{{ 'series.color' | translate }}</span>
                  </label>
                  <div class="flex items-center gap-3">
                    <input
                      type="color"
                      class="w-12 h-10 cursor-pointer rounded border border-base-300"
                      formControlName="color"
                      [attr.aria-label]="'a11y.color_swatch' | translate"
                    />
                    <input
                      type="text"
                      [id]="uid + '-color'"
                      class="input input-bordered flex-1"
                      formControlName="color"
                      placeholder="#3B82F6"
                    />
                  </div>
                </div>
              </form>
            }

            <!-- Step 2: Entity Template -->
            @if (currentStep() === 2) {
              <div class="space-y-4">
                @if (loadingSchema()) {
                  <div class="flex items-center justify-center py-12">
                    <span class="loading loading-spinner loading-lg" aria-hidden="true"></span>
                  </div>
                } @else if (templateProperties().length === 0) {
                  <div class="alert alert-info">
                    <span class="material-symbols-outlined" aria-hidden="true">info</span>
                    <span>{{ 'series.no_template_fields' | translate }}</span>
                  </div>
                } @else {
                  <p class="text-sm text-base-content/70 mb-4">
                    {{ 'series.template_intro' | translate }}
                  </p>
                  <form [formGroup]="templateForm">
                    <div class="grid grid-cols-1 md:grid-cols-2 gap-4">
                      @for (prop of templateProperties(); track prop.column_name) {
                        <div [class.md:col-span-2]="isWideField(prop)">
                          <app-edit-property
                            [property]="prop"
                            [formGroup]="templateForm"
                          ></app-edit-property>
                        </div>
                      }
                    </div>
                  </form>
                }
              </div>
            }

            <!-- Step 3: Schedule -->
            @if (currentStep() === 3) {
              <app-recurring-schedule-form
                [dtstart]="scheduleValue().dtstart"
                [dtend]="scheduleValue().dtend"
                [rrule]="scheduleValue().rrule"
                [timeSlotLabel]="'series.first_time_slot' | translate"
                [recurrenceLabel]="'series.recurrence_pattern' | translate"
                (valueChange)="onScheduleChange($event)"
              ></app-recurring-schedule-form>
            }

            <!-- Step 4: Preview & Create -->
            @if (currentStep() === 4) {
              <div class="space-y-4">
                @if (loadingPreview()) {
                  <div class="flex items-center justify-center py-12">
                    <span class="loading loading-spinner loading-lg" aria-hidden="true"></span>
                    <span class="ms-3">{{ 'series.generating_preview' | translate }}</span>
                  </div>
                } @else if (previewError()) {
                  <div class="alert alert-error">
                    <span class="material-symbols-outlined" aria-hidden="true">error</span>
                    <span>{{ previewError()! | translate }}</span>
                  </div>
                } @else {
                  <!-- Summary Card -->
                  <div class="card bg-base-200">
                    <div class="card-body">
                      <h4 class="card-title text-base">
                        @if (infoForm.value.color) {
                          <div
                            class="w-4 h-4 rounded-full"
                            [style.background-color]="infoForm.value.color"
                          ></div>
                        }
                        {{ infoForm.value.display_name }}
                      </h4>
                      @if (infoForm.value.description) {
                        <p class="text-sm text-base-content/70">{{ infoForm.value.description }}</p>
                      }

                      <div class="grid grid-cols-2 md:grid-cols-4 gap-4 mt-4">
                        <div>
                          <p class="text-xs text-base-content/60">{{ 'series.entity_type' | translate }}</p>
                          <p class="font-medium">{{ getEntityDisplayName() }}</p>
                        </div>
                        <div>
                          <p class="text-xs text-base-content/60">{{ 'series.first_occurrence' | translate }}</p>
                          <p class="font-medium">{{ formatDateTime(scheduleValue().dtstart) }}</p>
                        </div>
                        <div>
                          <p class="text-xs text-base-content/60">{{ 'series.duration' | translate }}</p>
                          <p class="font-medium">{{ formatDuration() }}</p>
                        </div>
                        <div>
                          <p class="text-xs text-base-content/60">{{ 'series.occurrences' | translate }}</p>
                          <p class="font-medium">{{ previewOccurrences().length }}{{ previewTruncated() ? '+' : '' }}</p>
                        </div>
                      </div>

                      <div class="mt-4">
                        <p class="text-xs text-base-content/60">{{ 'series.schedule' | translate }}</p>
                        <p class="font-medium">{{ getRRuleDescription() }}</p>
                        <p class="text-xs text-base-content/50 font-mono mt-1">{{ scheduleValue().rrule }}</p>
                      </div>
                    </div>
                  </div>

                  @if (previewTruncated()) {
                    <p class="text-sm text-base-content/70 m-0" data-testid="series-preview-limit">
                      {{ 'series.preview_limit_note' | translate: { count: previewDateLimit } }}
                    </p>
                  }

                  <!-- The entity's conflict check (v0.92.0): an integrator function named in
                       recurring_conflict_rpc lists the records each date overlaps. It only reports:
                       Create stays enabled whatever it returns, and when it fails. -->
                  @if (conflictRpc()) {
                    <div role="status" data-testid="series-conflicts">
                      @switch (conflictState()) {
                        @case ('checking') {
                          <div class="flex items-center gap-2 text-sm text-base-content/70">
                            <span class="loading loading-spinner loading-sm" aria-hidden="true"></span>
                            <span>{{ 'series.conflicts_checking' | translate }}</span>
                          </div>
                        }
                        @case ('failed') {
                          <div class="alert alert-warning">
                            <span class="material-symbols-outlined" aria-hidden="true">warning</span>
                            <span>{{ 'series.conflicts_failed' | translate }}</span>
                          </div>
                        }
                        @case ('done') {
                          @if (overlappingCount() > 0) {
                            <div class="alert alert-warning">
                              <span class="material-symbols-outlined" aria-hidden="true">warning</span>
                              <span>{{ 'series.conflicts_summary' | translate: { count: overlappingCount(), total: previewOccurrences().length } }}</span>
                            </div>
                          } @else {
                            <div class="alert alert-success">
                              <span class="material-symbols-outlined" aria-hidden="true">check_circle</span>
                              <span>{{ 'series.conflicts_none' | translate }}</span>
                            </div>
                          }
                        }
                      }
                    </div>
                  }

                  <!-- Occurrences Preview: the first PREVIEW_LIST_LIMIT dates, plus every later date that
                       overlaps. Rows the database refuses (an exclusion constraint on the entity itself) are
                       skipped at creation (skipConflicts), which the note below says. -->
                  <div class="border rounded-lg">
                    <div class="p-3 bg-base-200 border-b">
                      <span class="font-medium">{{ 'series.upcoming_occurrences' | translate }}</span>
                    </div>
                    <div class="max-h-72 overflow-y-auto">
                      @for (occ of listedOccurrences(); track occ.index) {
                        <div class="p-3 border-b last:border-b-0" [attr.data-occurrence]="occ.index">
                          <div class="flex items-center gap-3">
                            <span class="material-symbols-outlined text-base-content/40 text-sm" aria-hidden="true">event</span>
                            <span class="text-sm flex-1">{{ formatDateTime(occ.start) }}</span>
                          </div>
                          @if (occ.conflicts.length > 0) {
                            <ul class="list-none m-0 mt-1 ps-8 text-sm space-y-1">
                              @for (conflict of occ.conflicts; track $index) {
                                <!-- Inline flow, not flex: the badge starts the line and a long name wraps under it,
                                     so on a phone the badge stays with its record and the icon after the last word. -->
                                <li class="m-0 p-0">
                                  <span appContrastText class="badge badge-warning badge-sm align-middle me-1">{{ 'series.conflicts_overlaps' | translate }}</span>
                                  @if (conflict.entity_type && conflict.entity_id) {
                                    <!-- Only the name is underlined (the link is not marked by color alone); the icon
                                         font's own 24px rule outranks text-sm, hence the important modifier. -->
                                    <a class="link no-underline"
                                       [routerLink]="['/view', conflict.entity_type, conflict.entity_id]"
                                       target="_blank" rel="noopener">
                                      <span class="underline">{{ conflict.display_name }}</span><span class="sr-only"> ({{ 'a11y.opens_new_tab' | translate }})</span>
                                      <span class="material-symbols-outlined !text-sm align-middle ms-1" aria-hidden="true">open_in_new</span>
                                    </a>
                                  } @else {
                                    <span>{{ conflict.display_name }}</span>
                                  }
                                </li>
                              }
                            </ul>
                          }
                        </div>
                      }
                      @if (hiddenOccurrenceCount() > 0) {
                        <div class="p-3 text-center text-sm text-base-content/50">
                          {{ 'series.more_occurrences' | translate: { count: hiddenOccurrenceCount() } }}
                        </div>
                      }
                    </div>
                  </div>
                  <p class="text-xs text-base-content/60 m-0">{{ 'series.preview_skip_note' | translate }}</p>

                  @if (createError()) {
                    <div class="alert alert-error">
                      <span class="material-symbols-outlined" aria-hidden="true">error</span>
                      <!-- The server's message, else the translated fallback key (the pipe returns non-keys as given) -->
                      <span>{{ createError()! | translate }}</span>
                    </div>
                  }
                }
              </div>
            }
          </div>

      <!-- Footer with Navigation -->
      <div class="cos-modal-action border-t pt-4 mt-4">
        <button type="button" class="btn btn-ghost" (click)="onCancel()" [disabled]="creating()">
          {{ 'action.cancel' | translate }}
        </button>

        <div class="flex-1"></div>

        @if (currentStep() > 1) {
          <button type="button" class="btn btn-outline" (click)="prevStep()" [disabled]="creating()">
            <span class="material-symbols-outlined" aria-hidden="true">{{ isRtl() ? 'chevron_right' : 'chevron_left' }}</span>
            {{ 'action.back' | translate }}
          </button>
        }

        @if (currentStep() < 4) {
          <button
            type="button"
            class="btn btn-primary"
            (click)="nextStep()"
            [disabled]="!canProceed()"
          >
            {{ 'action.next' | translate }}
            <span class="material-symbols-outlined" aria-hidden="true">{{ isRtl() ? 'chevron_left' : 'chevron_right' }}</span>
          </button>
        } @else {
          <button
            type="button"
            class="btn btn-primary"
            (click)="createSeries()"
            [disabled]="creating() || loadingPreview() || previewOccurrences().length === 0"
          >
            @if (creating()) {
              <span class="loading loading-spinner loading-sm" aria-hidden="true"></span>
            }
            {{ 'series.create' | translate }}
          </button>
        }
      </div>
    </cos-modal>
  `
})
export class CreateSeriesWizardComponent implements OnChanges {
  // Incrementing counter → unique DOM id prefix per component instance.
  private static nextInstanceId = 0;
  public readonly uid = `create-series-wizard-${CreateSeriesWizardComponent.nextInstanceId++}`;

  private fb = inject(FormBuilder);
  private schemaService = inject(SchemaService);
  private recurringService = inject(RecurringService);
  /** The zone the series is stored in and its preview expands in. */
  private timeZone = inject(BROWSER_TIME_ZONE);
  private destroyRef = inject(DestroyRef);
  /** Back and Next point the reading direction's way (docs/development/ANGULAR.md, Directional Icons). */
  readonly isRtl = inject(LocaleService).isRtl;

  /** How many dates the preview lists before "+N more"; later dates that overlap are listed too. */
  static readonly PREVIEW_LIST_LIMIT = 20;
  /** Dates expanded, and checked for conflicts, in step 4. A longer series is cut off here. */
  static readonly PREVIEW_DATE_LIMIT = 100;

  @Input() isOpen = false;
  @Input() availableEntities: SchemaEntityTable[] = [];

  @Output() created = new EventEmitter<CreateSeriesResult>();
  @Output() cancel = new EventEmitter<void>();

  @ViewChild('stepContent') stepContent!: ElementRef<HTMLDivElement>;

  // Wizard state
  currentStep = signal(1);
  steps = [
    { id: 1, title: 'series.series_info', short: 'series.series_info_short' },
    { id: 2, title: 'series.template', short: 'series.template_short' },
    { id: 3, title: 'series.schedule', short: 'series.schedule_short' },
    { id: 4, title: 'series.preview', short: 'series.preview_short' }
  ];

  // Forms
  infoForm: FormGroup = this.fb.group({
    entity_table: ['', Validators.required],
    display_name: ['', Validators.required],
    description: [''],
    color: ['#3B82F6']
  });

  templateForm: FormGroup = this.fb.group({});

  // Schedule state (managed by shared component)
  scheduleValue = signal<RecurringScheduleValue>({
    dtstart: '',
    dtend: '',
    rrule: 'FREQ=WEEKLY;COUNT=10',
    duration: 'PT1H',
    isValid: false
  });

  // Schema loading
  loadingSchema = signal(false);
  entityProperties = signal<SchemaEntityProperty[]>([]);
  timeSlotPropertyName = signal<string>('time_slot');

  // Preview state
  loadingPreview = signal(false);
  previewError = signal<string | null>(null);
  /** The series has more dates than step 4 expands (PREVIEW_DATE_LIMIT). */
  previewTruncated = signal(false);
  readonly previewDateLimit = CreateSeriesWizardComponent.PREVIEW_DATE_LIMIT;
  previewOccurrences = signal<Array<{ start: string; end: string }>>([]);

  // Conflict check (v0.92.0): the selected entity's recurring_conflict_rpc, run on entering step 4.
  conflictRpc = signal<string | null>(null);
  conflictState = signal<'idle' | 'checking' | 'done' | 'failed'>('idle');
  conflicts = signal<SeriesConflict[]>([]);
  /** The in-flight check; unsubscribing cancels the request, so a reply for an older preview never lands. */
  private conflictSub: Subscription | null = null;

  /** The listed dates, 1-based like the function's occurrence_index, each with the records it overlaps. */
  listedOccurrences = computed(() => {
    const byOccurrence = new Map<number, SeriesConflict[]>();
    for (const conflict of this.conflicts()) {
      const index = Number(conflict.occurrence_index);
      byOccurrence.set(index, [...(byOccurrence.get(index) ?? []), conflict]);
    }
    return this.previewOccurrences()
      .map((occ, i) => ({ ...occ, index: i + 1, conflicts: byOccurrence.get(i + 1) ?? [] }))
      .filter(occ => occ.index <= CreateSeriesWizardComponent.PREVIEW_LIST_LIMIT || occ.conflicts.length > 0);
  });
  hiddenOccurrenceCount = computed(() => this.previewOccurrences().length - this.listedOccurrences().length);
  /** Dates with at least one overlap; rows whose index names no previewed date are ignored. */
  overlappingCount = computed(() => this.listedOccurrences().filter(occ => occ.conflicts.length > 0).length);

  // Creation state
  creating = signal(false);
  createError = signal<string | null>(null);

  /** The fields step 2 shows: the entity's properties a template can hold (templateProperties()). */
  templateProperties = computed(() => this.entityProperties());

  ngOnChanges(changes: SimpleChanges): void {
    if (changes['isOpen'] && this.isOpen) {
      this.resetWizard();
    }
  }

  private resetWizard(): void {
    this.currentStep.set(1);
    this.infoForm.reset({ color: '#3B82F6' });
    this.templateForm = this.fb.group({});
    this.scheduleValue.set({
      dtstart: '',
      dtend: '',
      rrule: 'FREQ=WEEKLY;COUNT=10',
      duration: 'PT1H',
      isValid: false
    });
    this.entityProperties.set([]);
    this.conflictRpc.set(null);
    this.cancelConflictCheck();
    this.previewOccurrences.set([]);
    this.previewError.set(null);
    this.previewTruncated.set(false);
    this.createError.set(null);
  }

  onEntityTypeChange(): void {
    const entityTable = this.infoForm.value.entity_table;
    if (!entityTable) return;

    // Get the time slot property name from the selected entity's metadata
    const selectedEntity = this.availableEntities.find(e => e.table_name === entityTable);
    if (selectedEntity?.recurring_property_name) {
      this.timeSlotPropertyName.set(selectedEntity.recurring_property_name);
    }
    this.conflictRpc.set(selectedEntity?.recurring_conflict_rpc || null);

    this.loadingSchema.set(true);
    this.schemaService.getProperties().pipe(
      map(allProps => templateProperties(allProps, entityTable, this.timeSlotPropertyName())),
      catchError(() => of([]))
    ).subscribe(properties => {
      this.entityProperties.set(properties);

      // Build template form
      this.buildTemplateForm(properties);
      this.loadingSchema.set(false);
    });
  }

  /** One control per template property; a column with a default is optional (#217). */
  private buildTemplateForm(properties: SchemaEntityProperty[]): void {
    this.templateForm = this.fb.group({});
    properties.forEach(prop => {
      const defaultValue = SchemaService.getDefaultValueForProperty(prop);
      this.templateForm.addControl(prop.column_name, this.fb.control(defaultValue, templateValidators(prop)));
    });
  }

  /**
   * The template as the API stores it (#216): date-times as UTC instants read in the browser's
   * zone, and blank fields left out so the worker's insert takes the column defaults (#217).
   * Throws ValueTransformError for a date-time that is not one.
   */
  private templateForApi(): Record<string, unknown> {
    return templateValuesForApi(this.templateForm.value, this.templateProperties(), this.timeZone, { dropBlank: true });
  }

  isWideField(prop: SchemaEntityProperty): boolean {
    // Wide fields span full width
    return prop.column_width === 2 ||
           prop.type === 16 || // TextLong
           prop.type === 7;    // GeoPoint
  }

  canProceed(): boolean {
    switch (this.currentStep()) {
      case 1:
        return this.infoForm.valid;
      case 2:
        return this.templateForm.valid;
      case 3:
        return this.scheduleValue().isValid;
      default:
        return true;
    }
  }

  onScheduleChange(value: RecurringScheduleValue): void {
    this.scheduleValue.set(value);
  }

  nextStep(): void {
    if (!this.canProceed()) return;

    const next = this.currentStep() + 1;
    if (next <= 4) {
      this.currentStep.set(next);
      this.scrollContentToTop();

      // Load preview when entering step 4
      if (next === 4) {
        this.loadPreview();
      }
    }
  }

  prevStep(): void {
    const prev = this.currentStep() - 1;
    if (prev >= 1) {
      this.cancelConflictCheck();
      this.currentStep.set(prev);
      this.scrollContentToTop();
    }
  }

  private scrollContentToTop(): void {
    // The cos-modal-box is the scrollable container (overflow-y: auto with max-height)
    const modalBox = this.stepContent?.nativeElement?.closest('.cos-modal-box');
    if (modalBox) {
      modalBox.scrollTo({ top: 0 });
    }
  }

  private loadPreview(): void {
    this.cancelConflictCheck();
    this.loadingPreview.set(true);
    this.previewError.set(null);
    this.previewOccurrences.set([]);
    this.previewTruncated.set(false);

    const schedule = this.scheduleValue();
    if (!schedule.dtstart) {
      this.previewError.set('error.recurrence_rule_unreadable');
      this.loadingPreview.set(false);
      return;
    }

    try {
      // Expanded in the series zone, as the worker will: 18:00 stays 18:00 local across DST.
      const occurrences = expandRecurrence({
        rrule: schedule.rrule,
        dtstart: schedule.dtstart,
        timeZone: this.timeZone,
        ...(schedule.dtend ? { end: schedule.dtend } : { durationMs: 60 * 60 * 1000 }),
        // One past the limit, to tell a series cut off at the limit from one that ends there.
        limit: CreateSeriesWizardComponent.PREVIEW_DATE_LIMIT + 1,
      });
      this.previewTruncated.set(occurrences.length > CreateSeriesWizardComponent.PREVIEW_DATE_LIMIT);
      this.previewOccurrences.set(occurrences
        .slice(0, CreateSeriesWizardComponent.PREVIEW_DATE_LIMIT)
        .map(({ start, end }) => ({ start, end })));
    } catch (e) {
      // Only a rule, date or duration core cannot read is the user's to fix; anything else is a bug,
      // rethrown for the error handler after step 4 says something went wrong.
      if (!(e instanceof RecurrenceError)) {
        this.previewError.set('error.generic');
        this.loadingPreview.set(false);
        throw e;
      }
      this.previewError.set('error.recurrence_rule_unreadable');
    }
    this.loadingPreview.set(false);
    this.checkConflicts();
  }

  /** Runs the entity's conflict check over the previewed dates, with the template as createSeries() sends it. */
  private checkConflicts(): void {
    this.cancelConflictCheck();
    const rpc = this.conflictRpc();
    const occurrences = this.previewOccurrences();
    if (!rpc || occurrences.length === 0) return;

    let template: Record<string, unknown>;
    try {
      template = this.templateForApi();
    } catch (e) {
      if (!(e instanceof ValueTransformError)) throw e;
      this.conflictState.set('failed');
      return;
    }

    this.conflictState.set('checking');
    this.conflictSub = this.recurringService.checkSeriesConflicts(rpc, template, occurrences)
      .pipe(takeUntilDestroyed(this.destroyRef))
      .subscribe({
        next: rows => {
          this.conflicts.set(Array.isArray(rows) ? rows : []);
          this.conflictState.set('done');
        },
        error: () => this.conflictState.set('failed')
      });
  }

  private cancelConflictCheck(): void {
    this.conflictSub?.unsubscribe();
    this.conflictSub = null;
    this.conflicts.set([]);
    this.conflictState.set('idle');
  }

  createSeries(): void {
    const schedule = this.scheduleValue();
    if (!this.infoForm.valid || !schedule.isValid) return;

    let entityTemplate: Record<string, unknown>;
    try {
      entityTemplate = this.templateForApi();
    } catch (e) {
      if (!(e instanceof ValueTransformError)) throw e;
      this.createError.set(e.message);
      return;
    }

    this.creating.set(true);
    this.createError.set(null);

    const params: CreateSeriesParams = {
      groupName: this.infoForm.value.display_name,
      groupDescription: this.infoForm.value.description || undefined,
      groupColor: this.infoForm.value.color || undefined,
      entityTable: this.infoForm.value.entity_table,
      entityTemplate,
      rrule: schedule.rrule,
      dtstart: schedule.dtstart,
      duration: schedule.duration,
      timezone: this.timeZone,
      timeSlotProperty: this.timeSlotPropertyName(),
      expandNow: true,
      skipConflicts: true
    };

    this.recurringService.createSeries(params).subscribe({
      next: (result) => {
        this.creating.set(false);
        if (result.success) {
          this.created.emit(result);
        } else {
          this.createError.set(result.message || 'series.create_failed');
        }
      },
      error: (err) => {
        this.creating.set(false);
        this.createError.set(err?.error?.message || 'series.create_failed');
      }
    });
  }

  getEntityDisplayName(): string {
    const table = this.infoForm.value.entity_table;
    const entity = this.availableEntities.find(e => e.table_name === table);
    return entity?.display_name || table;
  }

  formatDateTime(dateStr: string): string {
    if (!dateStr) return '-';
    try {
      return new Date(dateStr).toLocaleString(undefined, {
        weekday: 'short',
        month: 'short',
        day: 'numeric',
        year: 'numeric',
        hour: 'numeric',
        minute: '2-digit'
      });
    } catch {
      return dateStr;
    }
  }

  formatDuration(): string {
    const schedule = this.scheduleValue();
    if (!schedule.dtstart || !schedule.dtend) return '0m';

    const diffMs = new Date(schedule.dtend).getTime() - new Date(schedule.dtstart).getTime();
    if (diffMs <= 0) return '0m';

    const hours = Math.floor(diffMs / (1000 * 60 * 60));
    const minutes = Math.floor((diffMs % (1000 * 60 * 60)) / (1000 * 60));
    const parts: string[] = [];
    if (hours > 0) parts.push(`${hours}h`);
    if (minutes > 0) parts.push(`${minutes}m`);
    return parts.join(' ') || '0m';
  }

  getRRuleDescription(): string {
    const rrule = this.scheduleValue().rrule;
    if (!rrule) return '';
    return this.recurringService.describeRRule(rrule);
  }

  onCancel(): void {
    this.cancel.emit();
  }
}
