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

import { Component, input, computed, inject, ChangeDetectionStrategy, Type } from '@angular/core';
import { NgComponentOutlet, CommonModule } from '@angular/common';
import { DashboardWidget } from '../../interfaces/dashboard';
import { WidgetComponentRegistry } from '../../services/widget-component-registry.service';
import { SchemaService } from '../../services/schema.service';
import { TranslatePipe } from '../../pipes/translate.pipe';
import { EmptyStateComponent } from '../empty-state/empty-state.component';

/**
 * Widget Container Component
 *
 * Wrapper component that dynamically loads the correct widget component
 * based on the widget type.
 *
 * Responsibilities:
 * - Query WidgetComponentRegistry to get component class
 * - Render widget using NgComponentOutlet
 * - Display loading/error states
 * - Provide widget chrome (title, borders, DaisyUI card styling)
 * - Handle widget failures gracefully (Phase 1)
 * - Auto-refresh logic (Phase 2)
 */
@Component({
  selector: 'app-widget-container',
  imports: [CommonModule, NgComponentOutlet, TranslatePipe, EmptyStateComponent],
  templateUrl: './widget-container.component.html',
  styleUrl: './widget-container.component.css',
  changeDetection: ChangeDetectionStrategy.OnPush
})
export class WidgetContainerComponent {
  private registry = inject(WidgetComponentRegistry);
  private schema = inject(SchemaService);

  // Widget configuration from parent
  widget = input.required<DashboardWidget>();

  // Get component class from registry
  widgetComponent = computed<Type<any> | null>(() => {
    const widgetType = this.widget().widget_type;
    const component = this.registry.getComponent(widgetType);

    if (!component) {
      console.error(`[WidgetContainerComponent] No component registered for widget type: ${widgetType}`);
    }

    return component;
  });

  // Error state (when widget component not found)
  hasError = computed(() => {
    return this.widgetComponent() === null;
  });

  /**
   * The widget reads an entity missing from the caller's schema: turned off (v0.100.0), renamed or
   * not readable. It shows the not-available state instead of loading, so it neither sends a request
   * that RLS empties nor links to a page that is not there. Until the schema loads it renders as before.
   */
  entityUnavailable = computed(() => {
    const widget = this.widget();
    const key = widget.entity_key || widget.config?.['entityKey'];
    if (!key) return false;
    const rows = this.schema.entityRows();
    return rows !== undefined && !rows.some(row => row.table_name === key);
  });

  // Widget title (optional)
  title = computed(() => {
    return this.widget().title;
  });

  // Visual-only widgets (image) don't need card chrome
  borderless = computed(() => {
    return this.widget().widget_type === 'image';
  });

  // Inputs to pass to dynamic widget component
  widgetInputs = computed(() => {
    return {
      widget: this.widget()
    };
  });

  /**
   * Retry loading widget (Phase 1: just reload page, Phase 2: re-fetch data)
   */
  retry(): void {
    // TODO: Phase 2 - trigger widget data refresh
  }
}
