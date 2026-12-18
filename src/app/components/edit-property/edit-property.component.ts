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

import { Component, inject, input, output, computed, ChangeDetectionStrategy, signal, DestroyRef, ViewChild } from '@angular/core';
import { SchemaEntityProperty, EntityPropertyType, FileReference, GalleryImage, PhotoGalleryConfig } from '../../interfaces/entity';
import { FilterCriteria } from '../../interfaces/query';

import { Observable, map, merge, of, catchError } from 'rxjs';
import { takeUntilDestroyed } from '@angular/core/rxjs-interop';
import { debounceTime } from 'rxjs/operators';
import { DataService } from '../../services/data.service';
import { FileUploadService } from '../../services/file-upload.service';
import { SchemaService } from '../../services/schema.service';
import { GalleryService } from '../../services/gallery.service';
import { NgxMaskDirective, provideNgxMask } from 'ngx-mask';
import { NgxCurrency } from '@dintecom/ngx-currency';
import { FormGroup, FormControl, ReactiveFormsModule } from '@angular/forms';
import { CommonModule } from '@angular/common';
import { GeoPointMapComponent } from '../geo-point-map/geo-point-map.component';
import { GeoPolygonMapComponent } from '../geo-polygon-map/geo-polygon-map.component';
import { EditTimeSlotComponent } from '../edit-time-slot/edit-time-slot.component';
import { PaymentBadgeComponent } from '../payment-badge/payment-badge.component';
import { FkSearchModalComponent } from '../fk-search-modal/fk-search-modal.component';
import { MarkdownEditorComponent } from '../markdown-editor/markdown-editor.component';
import { PhotoGalleryEditorComponent } from '../photo-gallery-editor/photo-gallery-editor.component';
import { FileThumbnailComponent } from '../file-thumbnail/file-thumbnail.component';
import { FileDeletedChipComponent } from '../file-deleted-chip/file-deleted-chip.component';
import { TranslatePipe } from '../../pipes/translate.pipe';
import { HelpToggletipComponent } from '../help-toggletip/help-toggletip.component';
import { TreeSelectComponent, TreeSelectOption } from '../tree-select/tree-select.component';
import { DimensionService } from '../../services/dimension.service';
import { buildTree, isFileDeleted, isFillExempt } from '@civic-os/core';
import { switchMap } from 'rxjs/operators';

@Component({
    selector: 'app-edit-property',
    changeDetection: ChangeDetectionStrategy.OnPush,
    templateUrl: './edit-property.component.html',
    styleUrl: './edit-property.component.css',
    imports: [
    HelpToggletipComponent,
    CommonModule,
    NgxMaskDirective,
    NgxCurrency,
    ReactiveFormsModule,
    GeoPointMapComponent,
    GeoPolygonMapComponent,
    EditTimeSlotComponent,
    PaymentBadgeComponent,
    FkSearchModalComponent,
    PhotoGalleryEditorComponent,
    MarkdownEditorComponent,
    FileThumbnailComponent,
    FileDeletedChipComponent,
    TreeSelectComponent,
    TranslatePipe
],
    providers: [
        provideNgxMask(),
    ]
})
export class EditPropertyComponent {
  /** Whether the field description is shown under the label (the label's help toggletip, issue #130). */
  readonly descriptionOpen = signal(false);
  /** id of the shown description, unique per field on a page. */
  readonly helpPanelId = computed(() => `edit-help-${this.prop().table_name}-${this.prop().column_name}`);

  private data = inject(DataService);
  private fileUpload = inject(FileUploadService);
  private schema = inject(SchemaService);
  private galleryService = inject(GalleryService);
  private dimensions = inject(DimensionService);
  private destroyRef = inject(DestroyRef);

  /** Reference to gallery editor for deferred reorder save (v0.47.0) */
  @ViewChild(PhotoGalleryEditorComponent) galleryEditor?: PhotoGalleryEditorComponent;

  prop = input.required<SchemaEntityProperty>({ alias: 'property' });
  form = input.required<FormGroup>({ alias: 'formGroup' });
  entityType = input<string>('');
  entityId = input<string>('');
  compact = input(false);

  // Gallery outputs (v0.47.0)
  galleryChanged = output<void>();
  draftGalleryCreated = output<{ columnName: string; galleryId: string }>();

  public selectOptions$?: Observable<{id: number, text: string}[]>;
  public rpcSelectOptions = signal<{id: number, text: string}[]>([]);  // Signal-driven FK options for RPC mode (v0.44.0)
  public useRpcOptions = signal(false);  // Whether this FK uses RPC-driven options
  public statusOptions$?: Observable<{id: number, text: string, color: string | null}[]>;
  public categoryOptions$?: Observable<{id: number, text: string, color: string | null}[]>;

  // Full category options (with colors) loaded from SchemaService — used for both
  // standard and RPC-driven category dropdowns. RPC mode filters by available IDs
  // but preserves colors from the full set.
  public allCategoryOptions = signal<{id: number, text: string, color: string | null}[]>([]);
  public filteredCategoryOptions = computed(() => {
    if (!this.useRpcOptions()) return this.allCategoryOptions();
    const availableIds = new Set(this.rpcSelectOptions().map(o => o.id));
    return this.allCategoryOptions().filter(c => availableIds.has(c.id));
  });

  propType = computed(() => this.prop().type);

  // Dimension property type (v0.86.0): the registered dimension's rows for the tree select
  public dimensionOptions = signal<TreeSelectOption[]>([]);
  /**
   * hide_when_single: the dimension has exactly one active row, so the field is hidden and holds that row.
   * Every report still has the axis; nobody has to pick the only choice.
   */
  public hideSingleDimension = signal(false);
  /** A record cannot be placed under itself or a descendant: disable both when editing a dimension's own parent. */
  public dimensionDisabledIds = computed<ReadonlySet<number>>(() => {
    const prop = this.prop();
    const self = Number(this.entityId());
    if (this.propType() !== EntityPropertyType.Dimension || !this.entityId() || !Number.isFinite(self)
        || prop.join_table !== prop.table_name) {
      return new Set<number>();
    }
    const tree = buildTree(this.dimensionOptions(), { key: 'id', parent: 'parent_id' });
    return new Set<number>([self, ...tree.descendants(self).map(Number)]);
  });

  // FK search modal state (v0.45.0)
  showFkSearchModal = signal(false);
  selectedDisplayName = signal('');
  useFkSearchModal = computed(() => {
    const type = this.propType();
    if (type === EntityPropertyType.User) return true;
    return this.prop().fk_search_modal === true && type === EntityPropertyType.ForeignKeyName;
  });
  // Server-side computed column filter for FK search modal (v0.53.0)
  // When options_filter_column is set, builds a FilterCriteria that the modal
  // applies as ?{column}=is.true — avoids fetching all IDs via RPC.
  computedFilter = computed<FilterCriteria | null>(() => {
    const prop = this.prop();
    if (prop.options_filter_column && this.useFkSearchModal()) {
      return { column: prop.options_filter_column, operator: 'is', value: 'true' };
    }
    return null;
  });
  private suppressDisplayNameResolve = false;

  /**
   * Computed signal to check if field is required.
   * Returns true if:
   *   1. Column is NOT NULL at database level (!is_nullable), OR
   *   2. Column has a 'required' validation rule
   *
   * This is important for Virtual Entities (VIEWs) where columns are often
   * nullable at the schema level but have required validation rules.
   */
  isRequired = computed(() => {
    const prop = this.prop();
    if (!prop.is_nullable) return true;
    return prop.validation_rules?.some(r => r.type === 'required') ?? false;
  });

  /**
   * Property types rendered by child components that expose no element with
   * id=column_name, so the outer <label [for]> would dangle (S2). For these the
   * label's `for` is dropped and the branch wrapper carries role="group" +
   * aria-label instead. Native-input branches keep the label[for]/id wiring.
   */
  isCustomWidget = computed(() => {
    const t = this.propType();
    return t === EntityPropertyType.TimeSlot
        || t === EntityPropertyType.RecurringTimeSlot
        || t === EntityPropertyType.GeoPoint
        || t === EntityPropertyType.GeoPolygon
        || t === EntityPropertyType.PhotoGallery
        || t === EntityPropertyType.Payment
        || t === EntityPropertyType.Markdown
        || t === EntityPropertyType.ManyToMany;
  });

  // File upload state
  uploadingFile = signal(false);
  uploadError = signal<string | null>(null);
  currentFile = signal<FileReference | null>(null);
  /** A deleted file (v0.97.0) keeps its name and the Deleted chip; a new upload replaces it. */
  protected readonly isFileDeleted = isFileDeleted;

  public EntityPropertyType = EntityPropertyType;

  /**
   * Loads a Dimension's registry row and rows. On an empty control (a new record) the dimension's active
   * default is preselected, so a required column validates and the user sees the value the server would
   * fill. With hide_when_single and exactly one active row, the field is hidden and set to that row. A column
   * the default fill skips (v0.94.0) does neither: empty means unassigned, so it stays empty and visible.
   */
  private loadDimension(prop: SchemaEntityProperty): void {
    this.dimensions.getDimensionFor(prop).pipe(
      switchMap(dim => {
        if (!dim) return of({ dim, rows: [] as TreeSelectOption[] });
        return this.dimensions.getOptions(dim).pipe(map(rows => ({ dim, rows })));
      }),
      takeUntilDestroyed(this.destroyRef),
    ).subscribe(({ dim, rows }) => {
      this.dimensionOptions.set(rows);
      if (!dim || isFillExempt(dim, prop)) return;
      const control = this.form().get(prop.column_name);
      const empty = control?.value === null || control?.value === undefined || control?.value === '';
      const active = rows.filter(r => r.active);
      if (dim.hide_when_single && active.length === 1 && (empty || control?.value === active[0].id)) {
        if (empty) control?.setValue(active[0].id);
        this.hideSingleDimension.set(true);
      } else if (empty && dim.default_value_id !== null && active.some(r => r.id === dim.default_value_id)) {
        control?.setValue(dim.default_value_id);
      }
    });
  }

  ngOnInit() {
    const prop = this.prop();

    if (this.propType() === EntityPropertyType.Dimension) {
      this.loadDimension(prop);
    }

    // Load FK options — branch on fk_search_modal (v0.45.0) > options_source_rpc (v0.44.0) > default
    if(this.propType() == EntityPropertyType.ForeignKeyName || this.propType() == EntityPropertyType.User) {
      if (this.useFkSearchModal()) {
        // FK search modal mode: resolve display name for current value
        const currentId = this.form().get(prop.column_name)?.value;
        if (currentId != null) {
          this.resolveDisplayName(prop, currentId);
        }
        // Watch for programmatic changes (e.g., query param pre-fill on Create page).
        // Skip when the change came from onFkSearchConfirm (which already sets the display name).
        this.form().get(prop.column_name)?.valueChanges.pipe(
          takeUntilDestroyed(this.destroyRef)
        ).subscribe(value => {
          if (this.suppressDisplayNameResolve) {
            this.suppressDisplayNameResolve = false;
            return;
          }
          if (value != null && value !== 'null') {
            this.resolveDisplayName(this.prop(), value);
          } else {
            this.selectedDisplayName.set('');
          }
        });
        // Load RPC options if configured (for modal's RPC mode), but skip when
        // options_filter_column is set — the server-side filter replaces ID pre-fetch (v0.53.0)
        if (prop.options_source_rpc && !prop.options_filter_column) {
          this.useRpcOptions.set(true);
          this.loadOptionsFromRpc(prop);
          this.setupDependencyWatchers(prop);
        }
      } else if (prop.options_source_rpc) {
        this.useRpcOptions.set(true);
        this.loadOptionsFromRpc(prop);
        this.setupDependencyWatchers(prop);
      } else {
        this.selectOptions$ = this.data.getData({
          key: prop.join_table,
          fields: ['id:' + prop.join_column, 'display_name'],
          orderField: 'id',
        })
        .pipe(map(data => {
          return data.map(d => {
            return {
              id: d.id!,
              text: d.display_name,
            }
          });
        }));
      }
    }

    // Load Status options from cached SchemaService
    // Uses get_statuses_for_entity RPC with caching to avoid redundant calls
    if(this.propType() == EntityPropertyType.Status && prop.status_entity_type) {
      this.statusOptions$ = this.schema.getStatusesForEntity(prop.status_entity_type)
        .pipe(map(statuses => {
          return statuses.map(s => ({
            id: s.id,
            text: s.display_name,
            color: s.color
          }));
        }));
    }

    // Load Category options from cached SchemaService (v0.34.0)
    // Supports RPC-driven options with depends_on_columns (v0.48.0+ workflow dogfood)
    if(this.propType() == EntityPropertyType.Category && prop.category_entity_type) {
      // Always load full category set (for colors/display names)
      this.schema.getCategoriesForEntity(prop.category_entity_type)
        .pipe(
          map(categories => categories.map(c => ({ id: c.id, text: c.display_name, color: c.color }))),
          takeUntilDestroyed(this.destroyRef)
        )
        .subscribe(options => this.allCategoryOptions.set(options));

      if (prop.options_source_rpc) {
        // RPC mode: filter full category set by available IDs returned from RPC
        this.useRpcOptions.set(true);
        this.loadOptionsFromRpc(prop);
        this.setupDependencyWatchers(prop);
      } else {
        // Standard mode: use all categories directly
        this.categoryOptions$ = this.schema.getCategoriesForEntity(prop.category_entity_type)
          .pipe(map(categories => {
            return categories.map(c => ({
              id: c.id,
              text: c.display_name,
              color: c.color
            }));
          }));
      }
    }

    // Load existing file reference if this is a file field
    // This is a one-time load on init, similar to loading FK options above
    if (this.propType() === EntityPropertyType.File ||
        this.propType() === EntityPropertyType.FileImage ||
        this.propType() === EntityPropertyType.FilePDF) {
      const fileValue = this.form().get(prop.column_name)?.value;

      if (fileValue) {
        // Check if it's an embedded file object (from edit page load) or UUID string
        if (typeof fileValue === 'object' && fileValue.id) {
          // Already have file metadata from initial load
          this.currentFile.set(fileValue);
        } else if (typeof fileValue === 'string') {
          // Have UUID, need to fetch metadata
          this.fileUpload.getFile(fileValue).then(fileRef => {
            if (fileRef) {
              this.currentFile.set(fileRef);
            }
          }).catch(err => {
            console.error('Failed to load file metadata:', err);
          });
        }
      }
    }

    // Load gallery config for PhotoGallery type properties (v0.47.0)
    this.loadGalleryConfig();

    // Note: Value transformation for datetime-local and money inputs
    // is now handled in edit.page.ts when creating FormControls.
    // This ensures transformation happens when data arrives, not when component initializes.
  }

  /**
   * Load FK options from a custom RPC instead of the default table query.
   * Uses signal (rpcSelectOptions) instead of Observable reassignment to ensure
   * OnPush change detection picks up updates from dependency watchers.
   * Invalidates the current selection if it's no longer in the returned options.
   */
  private loadOptionsFromRpc(prop: SchemaEntityProperty) {
    const dependsOn = this.buildDependsOn(prop);
    this.data.callRpc(prop.options_source_rpc!, {
      p_id: this.entityId() || null,
      p_depends_on: dependsOn
    }).pipe(
      map((data: any[]) => data.map(d => ({ id: d.id, text: d.display_name }))),
      catchError(err => {
        console.error(`options_source_rpc '${prop.options_source_rpc}' failed:`, err);
        return of([]);
      })
    ).subscribe(options => {
      this.rpcSelectOptions.set(options);
      // Invalidate current selection if no longer in options.
      // Skip for FK search modals — user explicitly selected via search; the modal
      // handles its own filtering and the saved value may not be in this page of results.
      const currentValue = this.form().get(prop.column_name)?.value;
      if (currentValue != null && !this.useFkSearchModal()) {
        const validIds = new Set(options.map(o => String(o.id)));
        if (!validIds.has(String(currentValue))) {
          this.form().get(prop.column_name)?.setValue(null);
          this.form().get(prop.column_name)?.markAsTouched();
        }
      }
    });
  }

  /**
   * Build the p_depends_on JSONB payload from current form field values.
   */
  private buildDependsOn(prop: SchemaEntityProperty): Record<string, any> {
    if (!prop.depends_on_columns?.length) return {};
    const result: Record<string, any> = {};
    for (const col of prop.depends_on_columns) {
      const control = this.form().get(col);
      if (!control) {
        console.warn(`options_source_rpc: depends_on_columns references '${col}' but no form control found for ${prop.table_name}.${prop.column_name}`);
      }
      result[col] = control?.value ?? null;
    }
    return result;
  }

  /**
   * Watch dependency form controls for changes and re-fetch RPC options.
   * Debounces rapid changes (300ms) to avoid excessive API calls.
   */
  private setupDependencyWatchers(prop: SchemaEntityProperty) {
    if (!prop.depends_on_columns?.length) return;

    const controls = prop.depends_on_columns
      .map(col => this.form().get(col))
      .filter((c): c is FormControl => c !== null);

    if (controls.length === 0) return;

    merge(...controls.map(c => c.valueChanges)).pipe(
      debounceTime(300),
      takeUntilDestroyed(this.destroyRef)
    ).subscribe(() => {
      this.loadOptionsFromRpc(prop);
    });
  }

  /**
   * Resolve display name for a FK value by querying the related table.
   * Used when fk_search_modal is true and the form loads with a pre-set FK ID.
   */
  private resolveDisplayName(prop: SchemaEntityProperty, id: number | string): void {
    this.data.getData({
      key: prop.join_table,
      fields: ['id:' + (prop.join_column || 'id'), 'display_name'],
      filters: [{ column: prop.join_column || 'id', operator: 'eq', value: String(id) }]
    }).pipe(
      catchError(() => of([])),
      takeUntilDestroyed(this.destroyRef)
    ).subscribe(results => {
      if (results.length > 0) {
        this.selectedDisplayName.set(results[0].display_name);
      }
    });
  }

  /**
   * Handle FK search modal confirmation.
   * Updates the form control and display name.
   */
  onFkSearchConfirm(selection: {id: number | string, displayName: string} | null): void {
    const control = this.form().get(this.prop().column_name);
    this.suppressDisplayNameResolve = true; // Prevent valueChanges from re-resolving
    control?.setValue(selection?.id ?? null);
    control?.markAsDirty();
    this.selectedDisplayName.set(selection?.displayName ?? '');
    this.showFkSearchModal.set(false);
  }

  public onMapValueChange(ewkt: string) {
    // FormControl setValue automatically triggers change detection in OnPush
    // No setTimeout needed with Angular's reactive forms
    const prop = this.prop();
    const form = this.form();
    form.get(prop.column_name)?.setValue(ewkt);
    form.get(prop.column_name)?.markAsDirty();
  }

  /**
   * Get the color of the currently selected status option
   * Used to style the select border
   */
  getSelectedStatusColor(options: {id: number, text: string, color: string | null}[]): string | null {
    const selectedId = this.form().get(this.prop().column_name)?.value;
    if (!selectedId) return null;
    const selected = options.find(o => o.id === +selectedId);
    return selected?.color || null;
  }

  /**
   * Get a semi-transparent background color based on the selected status
   * Converts hex color to rgba with 15% opacity
   */
  getSelectedStatusBackgroundColor(options: {id: number, text: string, color: string | null}[]): string | null {
    const color = this.getSelectedStatusColor(options);
    if (!color) return null;

    // Convert hex to RGB and add transparency
    const hex = color.replace('#', '');
    const r = parseInt(hex.substring(0, 2), 16);
    const g = parseInt(hex.substring(2, 4), 16);
    const b = parseInt(hex.substring(4, 6), 16);
    return `rgba(${r}, ${g}, ${b}, 0.15)`;
  }

  /**
   * Get the color of the currently selected category option (mirrors status color)
   */
  getSelectedCategoryColor(options: {id: number, text: string, color: string | null}[]): string | null {
    const selectedId = this.form().get(this.prop().column_name)?.value;
    if (!selectedId) return null;
    const selected = options.find(o => o.id === +selectedId);
    return selected?.color || null;
  }

  /**
   * Get a semi-transparent background for the selected category (mirrors status bg)
   */
  getSelectedCategoryBackgroundColor(options: {id: number, text: string, color: string | null}[]): string | null {
    const color = this.getSelectedCategoryColor(options);
    if (!color) return null;
    const hex = color.replace('#', '');
    const r = parseInt(hex.substring(0, 2), 16);
    const g = parseInt(hex.substring(2, 4), 16);
    const b = parseInt(hex.substring(4, 6), 16);
    return `rgba(${r}, ${g}, ${b}, 0.15)`;
  }

  /**
   * Get custom validation message for a specific validation type.
   * Returns null if no custom message exists (triggering default message display).
   */
  getValidationMessage(type: string): string | null {
    const rules = this.prop().validation_rules;
    if (!rules || rules.length === 0) return null;
    const rule = rules.find(r => r.type === type);
    return rule?.message || null;
  }

  /**
   * Check if form control is invalid and touched (for conditional styling).
   * Used to skip status color styling when field needs validation highlight.
   */
  isControlInvalidAndTouched(columnName: string): boolean {
    const ctl = this.form().controls[columnName];
    return ctl?.invalid && ctl?.touched;
  }

  /**
   * Whether the validation error block is currently shown for a control.
   * Mirrors the template's error-display condition exactly (`invalid && (dirty
   * || touched)`) so that aria-invalid and aria-describedby track the visible
   * error state and don't emit aria-invalid=false noise.
   */
  isErrorShown(columnName: string): boolean {
    const ctl = this.form().controls[columnName];
    return !!ctl && ctl.invalid && (ctl.dirty || ctl.touched);
  }

  /**
   * Build the aria-describedby id list for a control: the sr-only description
   * (when the property has one), an optional branch-specific hint id (phone /
   * file), and the error block (when the error is showing). Ids are derived from
   * column_name so they are stable and unique per field. Returns null when there
   * is nothing to reference.
   */
  describedBy(extraId?: string): string | null {
    const col = this.prop().column_name;
    const ids: string[] = [];
    if (this.prop().description) ids.push(col + '-desc');
    if (extraId) ids.push(extraId);
    if (this.isErrorShown(col)) ids.push(col + '-error');
    return ids.length ? ids.join(' ') : null;
  }

  // Format phone number for display: 5551234567 → (555) 123-4567
  public getFormattedPhone(controlName: string): string {
    const rawValue = this.form().get(controlName)?.value;
    if (!rawValue) return '';

    // Remove all non-digits
    const digits = rawValue.replace(/\D/g, '');

    // Format based on length
    if (digits.length <= 3) {
      return digits ? `(${digits}` : '';
    } else if (digits.length <= 6) {
      return `(${digits.slice(0, 3)}) ${digits.slice(3)}`;
    } else {
      return `(${digits.slice(0, 3)}) ${digits.slice(3, 6)}-${digits.slice(6, 10)}`;
    }
  }

  // Handle phone input: format display, store raw digits
  public onPhoneInput(event: Event, controlName: string): void {
    const input = event.target as HTMLInputElement;
    const cursorPos = input.selectionStart || 0;

    // Calculate digits before cursor BEFORE we change input.value
    // This fixes cursor jumping when formatting adds/removes characters
    const digitsBeforeCursor = input.value.slice(0, cursorPos).replace(/\D/g, '').length;

    // Extract only digits
    const digits = input.value.replace(/\D/g, '').slice(0, 10);

    // Store raw digits in form control
    this.form().get(controlName)?.setValue(digits, { emitEvent: false });

    // Format for display
    const formatted = this.getFormattedPhone(controlName);
    input.value = formatted;

    // Restore cursor position (find position after same number of digits)
    let newCursorPos = 0;
    let digitCount = 0;

    for (let i = 0; i < formatted.length && digitCount < digitsBeforeCursor; i++) {
      if (/\d/.test(formatted[i])) digitCount++;
      newCursorPos = i + 1;
    }

    input.setSelectionRange(newCursorPos, newCursorPos);
  }

  /**
   * Mark phone control as touched on blur.
   * Required because phone input doesn't use formControlName binding.
   */
  public onPhoneBlur(controlName: string): void {
    this.form().get(controlName)?.markAsTouched();
  }

  /**
   * Handle file selection and upload
   */
  async onFileSelected(event: Event, controlName: string): Promise<void> {
    const input = event.target as HTMLInputElement;
    const file = input.files?.[0];
    if (!file) return;

    const prop = this.prop();
    const allowedTypes = this.getFileTypeValidation();
    const maxSize = this.getMaxFileSizeValidation();

    // Validate file
    const validationError = this.fileUpload.validateFile(file, allowedTypes, maxSize);
    if (validationError) {
      this.uploadError.set(validationError);
      input.value = ''; // Clear input
      return;
    }

    // Upload file
    this.uploadError.set(null);
    this.uploadingFile.set(true);

    try {
      const fileRef = await this.fileUpload.uploadFile(
        file,
        this.entityType(),
        this.entityId(),
        true, // Wait for thumbnails
        this.prop().column_name  // Track which property this file belongs to
      );

      // Store file reference ID in form control
      this.form().get(controlName)?.setValue(fileRef.id);
      this.form().get(controlName)?.markAsDirty();
      this.currentFile.set(fileRef);

      // Clear the file input so it doesn't show the old filename
      input.value = '';

    } catch (error: any) {
      this.uploadError.set(error.message || 'Upload failed');
      input.value = ''; // Clear input on error
    } finally {
      this.uploadingFile.set(false);
    }
  }

  /**
   * Get allowed file types from validation rules
   */
  private getFileTypeValidation(): string | undefined {
    const rule = this.prop().validation_rules?.find(r => r.type === 'fileType');
    return rule?.value;
  }

  /**
   * Get max file size from validation rules (in bytes)
   */
  private getMaxFileSizeValidation(): number | undefined {
    const rule = this.prop().validation_rules?.find(r => r.type === 'maxFileSize');
    return rule?.value ? parseInt(rule.value, 10) : undefined;
  }

  /**
   * Get accept attribute for file input from validation
   */
  getFileAccept(): string {
    const fileType = this.getFileTypeValidation();
    if (!fileType) return '*/*';

    // Convert MIME type to accept attribute
    // e.g., 'image/jpeg' → 'image/jpeg'
    // e.g., 'image/*' → 'image/*'
    return fileType;
  }

  /**
   * Clear file selection
   */
  onClearFile(controlName: string) {
    this.form().get(controlName)?.setValue(null);
    this.form().get(controlName)?.markAsDirty();
    this.currentFile.set(null);
    this.uploadError.set(null);
  }

  // --- Gallery (v0.47.0) ---

  galleryConfig = signal<PhotoGalleryConfig>({
    table_name: '', column_name: '', max_images: 20, allowed_types: 'image/*'
  });

  /**
   * Get gallery images from current form control value.
   * The form control holds the embedded gallery object from PostgREST.
   */
  getGalleryImages(): GalleryImage[] {
    const gallery = this.form().get(this.prop().column_name)?.value;
    if (!gallery?.photo_gallery_files) return [];
    return [...gallery.photo_gallery_files].sort((a: GalleryImage, b: GalleryImage) => a.sort_order - b.sort_order);
  }

  /**
   * Get gallery ID from current form control value.
   */
  getGalleryId(): string | null {
    const gallery = this.form().get(this.prop().column_name)?.value;
    return gallery?.id || null;
  }

  onGalleryChanged(): void {
    this.galleryChanged.emit();
  }

  onDraftGalleryCreated(galleryId: string): void {
    this.draftGalleryCreated.emit({ columnName: this.prop().column_name, galleryId });
  }

  /** Delegate gallery save (adds, removes, reorder) to the editor (called by parent on form save) */
  async saveGalleryChanges(): Promise<boolean> {
    if (this.galleryEditor) {
      return this.galleryEditor.saveChanges();
    }
    return true;
  }

  /**
   * Load gallery config for this property.
   * Called from ngOnInit for PhotoGallery type properties.
   */
  loadGalleryConfig(): void {
    if (this.propType() !== EntityPropertyType.PhotoGallery) return;
    this.galleryService.getConfig(this.prop().table_name, this.prop().column_name)
      .pipe(takeUntilDestroyed(this.destroyRef))
      .subscribe(config => this.galleryConfig.set(config));
  }
}
