/**
 * Copyright (C) 2023-2026 Civic OS, L3C
 * SPDX-License-Identifier: AGPL-3.0-or-later
 */

import { ComponentFixture, TestBed } from '@angular/core/testing';
import { provideZonelessChangeDetection, signal } from '@angular/core';
import { provideRouter, ActivatedRoute } from '@angular/router';
import { provideHttpClient, withXhr } from '@angular/common/http';
import { provideHttpClientTesting } from '@angular/common/http/testing';
import { of, Subject, BehaviorSubject } from 'rxjs';
import { convertToParamMap, ParamMap } from '@angular/router';
import { ProfilePage } from './profile.page';
import { ProfileService, ProfileExtension, UserPrivateRecord } from '../../services/profile.service';
import { NotificationService, NotificationPreference } from '../../services/notification.service';
import { AuthService } from '../../services/auth.service';
import { SchemaService } from '../../services/schema.service';
import { DataService } from '../../services/data.service';
import { UserManagementService } from '../../services/user-management.service';
import { LocaleService, LocaleInfo } from '../../services/locale.service';
import { RecordLinksService } from '../../services/record-links.service';

describe('ProfilePage', () => {
    let component: ProfilePage;
    let fixture: ComponentFixture<ProfilePage>;
    let mockProfileService: any;
    let mockNotificationService: any;
    let mockAuthService: any;
    let mockSchemaService: any;
    let mockDataService: any;
    let mockUserManagementService: any;
    let mockLocaleService: any;
    let paramMapSubject: BehaviorSubject<ParamMap>;

    const mockUser: UserPrivateRecord = {
        id: 'user-123',
        display_name: 'John Doe',
        first_name: 'John',
        last_name: 'Doe',
        email: 'john@example.com',
        phone: '5551230100'
    };

    const mockExtension: ProfileExtension = {
        table_name: 'borrowers',
        sort_order: 1,
        is_required: true,
        display_name: 'Borrower Profile',
        description: 'Library borrower info',
        user_fk_column: 'user_id',
        has_record: false
    };

    const mockEmailPref: NotificationPreference = {
        user_id: 'user-123',
        channel: 'email',
        enabled: true,
        email_address: 'john@example.com',
        created_at: '2024-01-01',
        updated_at: '2024-01-01'
    };

    beforeEach(async () => {
        // Start with empty paramMap (own profile)
        paramMapSubject = new BehaviorSubject<ParamMap>(convertToParamMap({}));

        mockProfileService = {
            getProfileExtensions: vi.fn().mockName("ProfileService.getProfileExtensions"),
            updateOwnProfile: vi.fn().mockName("ProfileService.updateOwnProfile"),
            getExtensionRecord: vi.fn().mockName("ProfileService.getExtensionRecord"),
            getCurrentUserPrivateRecord: vi.fn().mockName("ProfileService.getCurrentUserPrivateRecord"),
            getUserProfileRecord: vi.fn().mockName("ProfileService.getUserProfileRecord"),
            invalidateCache: vi.fn().mockName("ProfileService.invalidateCache")
        };
        mockNotificationService = {
            getUserPreferences: vi.fn().mockName("NotificationService.getUserPreferences"),
            updatePreference: vi.fn().mockName("NotificationService.updatePreference"),
            getBulkEmailSubscriptions: vi.fn().mockName("NotificationService.getBulkEmailSubscriptions"),
            updateBulkUnsubscribe: vi.fn().mockName("NotificationService.updateBulkUnsubscribe")
        };
        mockSchemaService = {
            getEntity: vi.fn().mockName("SchemaService.getEntity"),
            getPropsForDetail: vi.fn().mockName("SchemaService.getPropsForDetail"),
            init: vi.fn().mockName("SchemaService.init"),
            getEntities: vi.fn().mockName("SchemaService.getEntities"),
            getEntitiesForManagement: vi.fn().mockName("SchemaService.getEntitiesForManagement"),
            refreshEntitiesCache: vi.fn().mockName("SchemaService.refreshEntitiesCache"),
            refreshPropertiesCache: vi.fn().mockName("SchemaService.refreshPropertiesCache"),
            getPropertiesForEntity: vi.fn().mockName("SchemaService.getPropertiesForEntity"),
            getInverseRelationships: vi.fn().mockName("SchemaService.getInverseRelationships"),
            getEntityActions: vi.fn().mockName("SchemaService.getEntityActions")
        };
        mockDataService = {
            getInverseRelationshipData: vi.fn().mockName("DataService.getInverseRelationshipData"),
            executeRpc: vi.fn().mockName("DataService.executeRpc"),
            callRpc: vi.fn().mockName("DataService.callRpc"),
            getData: vi.fn().mockName("DataService.getData")
        };
        mockUserManagementService = {
            updateUserInfo: vi.fn().mockName("UserManagementService.updateUserInfo")
        };

        // Locale service mock
        mockLocaleService = {
            locale: signal('en'),
            supportedLocales: signal([
                { code: 'en', name: 'English', englishName: 'English' },
                { code: 'es', name: 'Español', englishName: 'Spanish' }
            ] as LocaleInfo[]),
            setLocale: vi.fn().mockName('setLocale'),
            isRtl: signal(false),
            getLocaleInfo: vi.fn().mockName('getLocaleInfo').mockReturnValue({ code: 'en', name: 'English', englishName: 'English' })
        };

        // Auth service mock with signal
        mockAuthService = {
            authenticated: signal(true),
            getCurrentUserId: vi.fn().mockName('getCurrentUserId').mockReturnValue(of('user-123')),
            isAdmin: vi.fn().mockName('isAdmin').mockReturnValue(false),
            userRoles: signal(['user']),
            hasPermission: vi.fn().mockName('hasPermission').mockReturnValue(false),
            login: vi.fn().mockName('login'),
            logout: vi.fn().mockName('logout'),
            keycloak: { tokenParsed: { sub: 'user-123' } },
            permissionsCache: signal(new Map()),
            permissionsLoaded: signal(true),
            isRealAdmin: vi.fn().mockName('isRealAdmin').mockReturnValue(false),
            realUserRoles: signal([])
        };

        // Default mocks
        mockProfileService.getCurrentUserPrivateRecord.mockReturnValue(of(mockUser));
        mockProfileService.getProfileExtensions.mockReturnValue(of([]));
        mockProfileService.getUserProfileRecord.mockReturnValue(of(mockUser));
        mockNotificationService.getUserPreferences.mockReturnValue(of([mockEmailPref]));
        mockNotificationService.updatePreference.mockReturnValue(of({ success: true }));
        mockNotificationService.getBulkEmailSubscriptions.mockReturnValue(of([]));
        mockNotificationService.updateBulkUnsubscribe.mockReturnValue(of({ success: true }));
        mockSchemaService.getEntities.mockReturnValue(of([]));
        mockSchemaService.getEntitiesForManagement.mockReturnValue(of([]));
        mockSchemaService.getInverseRelationships.mockReturnValue(of([]));
        mockSchemaService.getEntityActions.mockReturnValue(of([]));
        mockProfileService.getExtensionRecord.mockReturnValue(of([]));

        await TestBed.configureTestingModule({
            imports: [ProfilePage],
            providers: [
                provideZonelessChangeDetection(),
                provideHttpClient(withXhr()),
                provideHttpClientTesting(),
                provideRouter([]),
                { provide: ProfileService, useValue: mockProfileService },
                { provide: NotificationService, useValue: mockNotificationService },
                { provide: AuthService, useValue: mockAuthService },
                { provide: SchemaService, useValue: mockSchemaService },
                { provide: DataService, useValue: mockDataService },
                { provide: UserManagementService, useValue: mockUserManagementService },
                { provide: LocaleService, useValue: mockLocaleService },
                {
                    provide: ActivatedRoute,
                    useValue: { paramMap: paramMapSubject.asObservable() }
                }
            ]
        }).compileComponents();

        fixture = TestBed.createComponent(ProfilePage);
        component = fixture.componentInstance;
    });

    describe('Component Creation', () => {
        it('should create', () => {
            expect(component).toBeTruthy();
        });
    });

    describe('Own Profile (no userId param)', () => {
        it('should load user record on init', async () => {
            await fixture.whenStable();
            expect(component.userRecord()).toEqual(mockUser);
            expect(component.loading()).toBe(false);
            expect(component.isOwnProfile()).toBe(true);
            expect(component.canEditCoreInfo()).toBe(true);
        });

        it('should populate edit form when editing', async () => {
            await fixture.whenStable();
            component.startEditCoreInfo();
            expect(component.editingCoreInfo()).toBe(true);
            expect(component.editFirstName).toBe('John');
            expect(component.editLastName).toBe('Doe');
        });

        it('should cancel editing without saving', async () => {
            await fixture.whenStable();
            component.startEditCoreInfo();
            component.editFirstName = 'Changed';
            component.cancelEditCoreInfo();
            expect(component.editingCoreInfo()).toBe(false);
            expect(component.userRecord()!.first_name).toBe('John');
        });

        it('should call updateOwnProfile on save', async () => {
            mockProfileService.updateOwnProfile.mockReturnValue(of({
                success: true,
                message: 'Profile updated'
            }));

            await fixture.whenStable();
            component.startEditCoreInfo();
            component.editFirstName = 'Jane';
            component.editLastName = 'Smith';
            component.saveCoreInfo();

            expect(mockProfileService.updateOwnProfile).toHaveBeenCalledWith('Jane', 'Smith', '5551230100');
        });

        it('should not save if first name is empty', async () => {
            await fixture.whenStable();
            component.startEditCoreInfo();
            component.editFirstName = '';
            component.editLastName = 'Doe';
            component.saveCoreInfo();

            expect(mockProfileService.updateOwnProfile).not.toHaveBeenCalled();
        });
    });

    describe('Other User Profile (/profile/:userId)', () => {
        it('should load other user profile when userId param is present', async () => {
            mockAuthService.hasPermission.mockReturnValue(true);
            paramMapSubject.next(convertToParamMap({ userId: 'other-user-456' }));

            await fixture.whenStable();

            expect(component.isOwnProfile()).toBe(false);
            expect(component.targetUserId()).toBe('other-user-456');
            expect(mockProfileService.getUserProfileRecord).toHaveBeenCalledWith('other-user-456');
        });

        it('should set canEditCoreInfo to true when admin views other user', async () => {
            mockAuthService.hasPermission.mockReturnValue(true);
            paramMapSubject.next(convertToParamMap({ userId: 'other-user-456' }));

            await fixture.whenStable();

            expect(component.canEditCoreInfo()).toBe(true);
        });

        it('should set canEditCoreInfo to false when non-admin views other user', async () => {
            mockAuthService.hasPermission.mockReturnValue(false);
            paramMapSubject.next(convertToParamMap({ userId: 'other-user-456' }));

            await fixture.whenStable();

            expect(component.canEditCoreInfo()).toBe(false);
        });

        it('should set canEditCoreInfo to true for an admin who lacks the permission (issue #50)', async () => {
            mockAuthService.hasPermission.mockReturnValue(false);
            mockAuthService.isAdmin.mockReturnValue(true);
            paramMapSubject.next(convertToParamMap({ userId: 'other-user-456' }));

            await fixture.whenStable();

            expect(component.canEditCoreInfo()).toBe(true);
        });

        it('should show notFound when user does not exist', async () => {
            mockProfileService.getUserProfileRecord.mockReturnValue(of(null));
            paramMapSubject.next(convertToParamMap({ userId: 'nonexistent-uuid' }));

            await fixture.whenStable();

            expect(component.notFound()).toBe(true);
            expect(component.loading()).toBe(false);
        });

        it('should use userManagementService.updateUserInfo when saving other user', async () => {
            mockAuthService.hasPermission.mockReturnValue(true);
            mockUserManagementService.updateUserInfo.mockReturnValue(of({ success: true }));
            paramMapSubject.next(convertToParamMap({ userId: 'other-user-456' }));

            await fixture.whenStable();

            component.startEditCoreInfo();
            component.editFirstName = 'Updated';
            component.editLastName = 'Name';
            component.editPhone = '';
            component.saveCoreInfo();

            expect(mockUserManagementService.updateUserInfo).toHaveBeenCalledWith({
                user_id: 'other-user-456',
                first_name: 'Updated',
                last_name: 'Name',
                phone: undefined
            });
        });

        it('should load extensions with userId when viewing other user', async () => {
            mockAuthService.hasPermission.mockReturnValue(false);
            paramMapSubject.next(convertToParamMap({ userId: 'other-user-456' }));

            await fixture.whenStable();

            expect(mockProfileService.getProfileExtensions).toHaveBeenCalledWith('other-user-456');
        });
    });

    describe('permissions that load after the page (issue #148)', () => {
        // The extension Add and Edit buttons call auth.hasPermission() in the template, which reads its
        // cache untracked. They are safe because another user's profile renders only after
        // permissionsLoaded$ emits; this pins that guarantee.
        function addExtensionButton(): HTMLButtonElement | null {
            return fixture.nativeElement.querySelector('#ext-borrowers button.btn-primary');
        }

        it("shows another user's extension Add button once permissions load", async () => {
            mockProfileService.getProfileExtensions.mockReturnValue(of([mockExtension]));
            mockAuthService.permissionsLoaded.set(false);
            mockAuthService.hasPermission.mockReturnValue(false);
            paramMapSubject.next(convertToParamMap({ userId: 'other-user-456' }));
            fixture.detectChanges();
            await fixture.whenStable();

            expect(component.loading()).toBe(true);
            expect(mockProfileService.getUserProfileRecord).not.toHaveBeenCalled();
            expect(addExtensionButton()).toBeNull();

            mockAuthService.hasPermission.mockReturnValue(true);
            mockAuthService.permissionsLoaded.set(true);
            fixture.detectChanges();
            await fixture.whenStable();
            fixture.detectChanges();

            expect(component.isOwnProfile()).toBe(false);
            expect(mockAuthService.hasPermission).toHaveBeenCalledWith('borrowers', 'create');
            expect(addExtensionButton()).not.toBeNull();
        });
    });

    describe('Notification Preferences', () => {
        it('should load email preference', async () => {
            await fixture.whenStable();
            expect(component.emailPreference()).toEqual(mockEmailPref);
        });

        it('should toggle email preference', async () => {
            await fixture.whenStable();
            component.onEmailToggle(false);
            expect(mockNotificationService.updatePreference).toHaveBeenCalledWith('email', false);
        });
    });

    describe('Profile Extensions', () => {
        it('should load extensions', async () => {
            mockProfileService.getProfileExtensions.mockReturnValue(of([mockExtension]));

            fixture = TestBed.createComponent(ProfilePage);
            component = fixture.componentInstance;
            await fixture.whenStable();

            expect(component.extensions().length).toBe(1);
            expect(component.extensions()[0].table_name).toBe('borrowers');
        });

        it('should show correct badge for required incomplete extension', async () => {
            mockProfileService.getProfileExtensions.mockReturnValue(of([mockExtension]));

            fixture = TestBed.createComponent(ProfilePage);
            component = fixture.componentInstance;
            await fixture.whenStable();

            const ext = component.extensions()[0];
            expect(ext.is_required).toBe(true);
            expect(ext.has_record).toBe(false);
        });
    });

    describe('Phone Formatting', () => {
        it('should format phone digits as (XXX) XXX-XXXX', () => {
            expect(component.getFormattedPhone('5551234567')).toBe('(555) 123-4567');
        });

        it('should return empty string for empty phone', () => {
            expect(component.getFormattedPhone('')).toBe('');
            expect(component.getFormattedPhone(null)).toBe('');
        });

        it('should detect invalid phone (too short)', () => {
            component.editPhone = '555';
            expect(component.isPhoneInvalid()).toBe(true);
        });

        it('should accept valid 10-digit phone', () => {
            component.editPhone = '5551234567';
            expect(component.isPhoneInvalid()).toBe(false);
        });

        it('should accept empty phone (optional)', () => {
            component.editPhone = '';
            expect(component.isPhoneInvalid()).toBe(false);
        });
    });

    describe('Entity Actions', () => {
        it('should call getEntityActions for civic_os_users when profile loads', async () => {
            await fixture.whenStable();
            expect(mockSchemaService.getEntityActions).toHaveBeenCalledWith('civic_os_users');
        });

        it('should reload own profile on reloadProfile()', async () => {
            await fixture.whenStable();
            mockProfileService.getCurrentUserPrivateRecord.mockClear();

            component.reloadProfile();
            await fixture.whenStable();

            expect(mockProfileService.getCurrentUserPrivateRecord).toHaveBeenCalled();
        });

        it('should reload other user profile on reloadProfile()', async () => {
            mockAuthService.hasPermission.mockReturnValue(true);
            paramMapSubject.next(convertToParamMap({ userId: 'other-user-456' }));
            await fixture.whenStable();

            mockProfileService.getUserProfileRecord.mockClear();
            component.reloadProfile();
            await fixture.whenStable();

            expect(mockProfileService.getUserProfileRecord).toHaveBeenCalledWith('other-user-456');
        });
    });

    describe('Enriched User Data', () => {
        it('should include core user fields', async () => {
            await fixture.whenStable();

            const enriched = component.enrichedUserData();
            expect(enriched).toBeTruthy();
            expect(enriched!['id']).toBe('user-123');
            expect(enriched!['display_name']).toBe('John Doe');
            expect(enriched!['first_name']).toBe('John');
            expect(enriched!['last_name']).toBe('Doe');
            expect(enriched!['email']).toBe('john@example.com');
        });

        it('should include has_record from extension metadata', async () => {
            mockProfileService.getProfileExtensions.mockReturnValue(of([mockExtension]));

            fixture = TestBed.createComponent(ProfilePage);
            component = fixture.componentInstance;
            await fixture.whenStable();

            const enriched = component.enrichedUserData();
            expect(enriched).toBeTruthy();
            expect(enriched!['borrowers']).toEqual({ has_record: false });
        });

        it('should merge extension record data when available', async () => {
            const completedExtension: ProfileExtension = {
                ...mockExtension,
                has_record: true
            };
            mockProfileService.getProfileExtensions.mockReturnValue(of([completedExtension]));
            mockSchemaService.getEntity.mockReturnValue(of({ table_name: 'borrowers' } as any));
            mockSchemaService.getPropsForDetail.mockReturnValue(of([]));
            mockProfileService.getExtensionRecord.mockReturnValue(of([{ id: 'rec-5', status_id: 1, household_size: 3 }]));

            fixture = TestBed.createComponent(ProfilePage);
            component = fixture.componentInstance;
            await fixture.whenStable();

            const enriched = component.enrichedUserData();
            expect(enriched).toBeTruthy();
            expect(enriched!['borrowers']).toEqual({ id: 'rec-5', status_id: 1, household_size: 3, has_record: true });
        });

        it('should return null when no user record', async () => {
            mockProfileService.getCurrentUserPrivateRecord.mockReturnValue(of(null));

            fixture = TestBed.createComponent(ProfilePage);
            component = fixture.componentInstance;
            await fixture.whenStable();

            expect(component.enrichedUserData()).toBeNull();
        });

        it('should update reactively when extensionRecords changes', async () => {
            const completedExtension: ProfileExtension = {
                ...mockExtension,
                has_record: true
            };
            mockProfileService.getProfileExtensions.mockReturnValue(of([completedExtension]));
            mockSchemaService.getEntity.mockReturnValue(of({ table_name: 'borrowers' } as any));
            mockSchemaService.getPropsForDetail.mockReturnValue(of([]));
            // Phase 3 returns empty — no record found initially
            mockProfileService.getExtensionRecord.mockReturnValue(of([]));

            fixture = TestBed.createComponent(ProfilePage);
            component = fixture.componentInstance;
            await fixture.whenStable();

            // After Phase 3 with empty results: only has_record from extension metadata
            expect(component.enrichedUserData()!['borrowers']).toEqual({ has_record: true });

            // Simulate a later update (e.g., after creating a record and reloading)
            const recordsMap = new Map<string, any>();
            recordsMap.set('borrowers', { id: 'rec-5', status_id: 1 });
            component.extensionRecords.set(recordsMap);

            // Computed should reactively update with the full record
            expect(component.enrichedUserData()!['borrowers']).toEqual({ id: 'rec-5', status_id: 1, has_record: true });
        });
    });

    describe('Extension Navigation', () => {
        it('should use /profile returnTo for own profile edit', async () => {
            const routerSpy = vi.spyOn(component['router'], 'navigate').mockResolvedValue(true);
            await fixture.whenStable();

            component.navigateToEditExtension('borrowers', 'rec-1');

            expect(routerSpy).toHaveBeenCalledWith(['edit', 'borrowers', 'rec-1'], {
                queryParams: { returnTo: '/profile' }
            });
        });

        it('should use /profile/:userId returnTo for other user edit', async () => {
            const routerSpy = vi.spyOn(component['router'], 'navigate').mockResolvedValue(true);
            mockAuthService.hasPermission.mockReturnValue(true);
            paramMapSubject.next(convertToParamMap({ userId: 'other-456' }));

            await fixture.whenStable();

            component.navigateToEditExtension('borrowers', 'rec-1');

            expect(routerSpy).toHaveBeenCalledWith(['edit', 'borrowers', 'rec-1'], {
                queryParams: { returnTo: '/profile/other-456' }
            });
        });
    });

    describe('Admin link changes (v0.95.0)', () => {
        const linkedExt: ProfileExtension = { ...mockExtension, table_name: 'clients', display_name: 'Client', has_record: true, link_email_column: 'email' };
        let recordLinks: RecordLinksService;

        beforeEach(async () => {
            recordLinks = TestBed.inject(RecordLinksService);
            mockAuthService.isAdmin.mockReturnValue(true);
            mockAuthService.hasPermission.mockReturnValue(true);
            paramMapSubject.next(convertToParamMap({ userId: 'other-456' }));
            await fixture.whenStable();
        });

        it('offers unlink and move only to admins on another user\'s profile, for linked tables', () => {
            expect(component.canChangeLink(linkedExt)).toBe(true);
            expect(component.canChangeLink({ ...linkedExt, link_email_column: null })).toBe(false);
            mockAuthService.isAdmin.mockReturnValue(false);
            expect(component.canChangeLink(linkedExt)).toBe(false);
        });

        it('never offers them on the admin\'s own profile', async () => {
            paramMapSubject.next(convertToParamMap({}));
            await fixture.whenStable();
            expect(component.canChangeLink(linkedExt)).toBe(false);
        });

        it('asks before unlinking, then unlinks and reloads the profile', async () => {
            const unlink = vi.spyOn(recordLinks, 'unlinkRecord').mockReturnValue(of({ success: true }));
            component.startUnlink(linkedExt, 12);
            fixture.detectChanges();
            await fixture.whenStable();
            const dialog: HTMLElement = fixture.nativeElement.querySelector('[role="dialog"], dialog');
            expect(dialog?.textContent).toContain('Client');
            expect(unlink).not.toHaveBeenCalled();

            mockProfileService.getUserProfileRecord.mockClear();
            component.confirmLinkChange();
            expect(unlink).toHaveBeenCalledWith('clients', 12);
            expect(component.pendingLinkChange()).toBeNull();
            expect(mockProfileService.invalidateCache).toHaveBeenCalled();
            expect(mockProfileService.getUserProfileRecord).toHaveBeenCalledWith('other-456');
        });

        it('moves a record to the account the admin picks', () => {
            const move = vi.spyOn(recordLinks, 'moveRecord').mockReturnValue(of({ success: true }));
            component.startMove(linkedExt, 12);
            expect(component.movePicking()).toEqual({ ext: linkedExt, recordId: 12 });

            component.onMoveTargetPicked({ id: 'user-789', displayName: 'Amina Haddad' });
            expect(component.movePicking()).toBeNull();
            expect(component.pendingLinkChange()).toEqual(expect.objectContaining({
                kind: 'move', targetUserId: 'user-789', targetName: 'Amina Haddad'
            }));

            component.confirmLinkChange();
            expect(move).toHaveBeenCalledWith('clients', 12, 'user-789');
        });

        it('does nothing when the picker is closed or names the same user', () => {
            component.startMove(linkedExt, 12);
            component.onMoveTargetPicked(null);
            expect(component.pendingLinkChange()).toBeNull();

            component.startMove(linkedExt, 12);
            component.onMoveTargetPicked({ id: 'other-456', displayName: 'Same' });
            expect(component.pendingLinkChange()).toBeNull();
        });

        it('keeps the dialog open with the refusal in the reader\'s language', () => {
            vi.spyOn(recordLinks, 'moveRecord').mockReturnValue(of({
                success: false, messageKey: 'record_links.error.record_link_account_taken'
            }));
            component.startMove(linkedExt, 12);
            component.onMoveTargetPicked({ id: 'user-789', displayName: 'Amina Haddad' });
            component.confirmLinkChange();
            expect(component.pendingLinkChange()).not.toBeNull();
            expect(component.linkChangeError()).toBeTruthy();
            expect(component.linkChangeError()).not.toBe('record_links.error.record_link_account_taken');
            expect(component.linkChangeBusy()).toBe(false);
        });

        it('cancels a pending change, but not while it is being sent', () => {
            component.startUnlink(linkedExt, 12);
            component.linkChangeBusy.set(true);
            component.cancelLinkChange();
            expect(component.pendingLinkChange()).not.toBeNull();
            component.linkChangeBusy.set(false);
            component.cancelLinkChange();
            expect(component.pendingLinkChange()).toBeNull();
        });
    });
});
