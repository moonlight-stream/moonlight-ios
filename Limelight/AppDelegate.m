//
//  AppDelegate.m
//  Moonlight
//
//  Created by Diego Waxemberg on 1/17/14.
//  Copyright (c) 2014 Moonlight Stream. All rights reserved.
//

#import "AppDelegate.h"
#import "CryptoManager.h"
#import "KeychainManager.h"
#import "Settings+CoreDataClass.h"

#include "Limelight.h"

@implementation AppDelegate

@synthesize managedObjectContext = _managedObjectContext;
@synthesize managedObjectModel = _managedObjectModel;
@synthesize persistentStoreCoordinator = _persistentStoreCoordinator;

static NSOperationQueue* mainQueue;

#if TARGET_OS_TV
static NSString* DB_NAME = @"Moonlight_tvOS.bin";
#else
static NSString* DB_NAME = @"Limelight_iOS.sqlite";
#endif

static void liLogMessage(const char* format, ...)
{
    va_list va;
    va_start(va, format);
    vfprintf(stderr, format, va);
    va_end(va);
}

- (void)migrateUniqueIdToKeychain
{
    OSStatus status = errSecSuccess;
    NSString *kcUniqueId = [KeychainManager readUniqueId:&status];
    if (kcUniqueId.length > 0) {
        return;
    }

    if (status != errSecSuccess && status != errSecItemNotFound) {
        Log(LOG_E, @"Keychain unavailable during uniqueId migration (%d)", (int)status);
        return;
    }

    NSManagedObjectContext *context = [self managedObjectContext];
    if (context == nil) {
        return;
    }

    [context performBlockAndWait:^{
        NSFetchRequest *fetchRequest = [[NSFetchRequest alloc] init];
        NSEntityDescription *entity = [NSEntityDescription entityForName:@"Settings" inManagedObjectContext:context];
        [fetchRequest setEntity:entity];

        NSError *error = nil;
        NSArray *fetchedRecords = [context executeFetchRequest:fetchRequest error:&error];
        if (fetchedRecords == nil) {
            Log(LOG_E, @"Failed to fetch Settings for uniqueId migration: %@", error);
            return;
        }
        if (fetchedRecords.count == 0) {
            return;
        }

        Settings *settings = [fetchedRecords objectAtIndex:0];
        NSString *legacyUniqueId = settings.uniqueId;
        if (legacyUniqueId.length == 0) {
            return;
        }

        Log(LOG_I, @"Migrating uniqueId to Keychain");
        if ([KeychainManager writeUniqueId:legacyUniqueId]) {
            settings.uniqueId = nil;
            NSError *saveError = nil;
            if (![context save:&saveError]) {
                Log(LOG_E, @"Failed to clear legacy uniqueId from Core Data: %@", saveError);
            } else {
#if TARGET_OS_TV
                NSData *dbData = [NSData dataWithContentsOfURL:[self getStoreURL]];
                [[NSUserDefaults standardUserDefaults] setObject:dbData forKey:DB_NAME];
#endif
                Log(LOG_I, @"uniqueId migrated to Keychain");
            }
        } else {
            Log(LOG_E, @"Failed to migrate uniqueId to Keychain; preserving Core Data copy");
        }
    }];
}

- (NSData*)readLegacyCryptoObject:(NSString*)item
{
#if TARGET_OS_TV
    return [[NSUserDefaults standardUserDefaults] dataForKey:item];
#else
    NSURL *url = [[self applicationDocumentsDirectory] URLByAppendingPathComponent:item];
    return [NSData dataWithContentsOfURL:url];
#endif
}

- (void)deleteLegacyCryptoObject:(NSString*)item
{
#if TARGET_OS_TV
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    if ([defaults objectForKey:item] != nil) {
        [defaults removeObjectForKey:item];
    }
#else
    NSURL *url = [[self applicationDocumentsDirectory] URLByAppendingPathComponent:item];
    NSFileManager *fileManager = [NSFileManager defaultManager];
    if ([fileManager fileExistsAtPath:url.path]) {
        NSError *error = nil;
        if (![fileManager removeItemAtURL:url error:&error]) {
            Log(LOG_W, @"Failed to remove legacy crypto file %@: %@", item, error);
        }
    }
#endif
}

- (void)deleteLegacyClientKeyPair
{
    [self deleteLegacyCryptoObject:@"client.crt"];
    [self deleteLegacyCryptoObject:@"client.key"];
    [self deleteLegacyCryptoObject:@"client.p12"];
}

- (void)migrateClientKeyPairToKeychain
{
    OSStatus status = errSecSuccess;
    SecIdentityRef existingIdentity = [KeychainManager copyClientIdentity:&status];
    if (existingIdentity != NULL) {
        CFRelease(existingIdentity);
        [self deleteLegacyClientKeyPair];
        return;
    }

    if (status != errSecSuccess && status != errSecItemNotFound) {
        Log(LOG_E, @"Keychain unavailable during client keypair migration (%d)", (int)status);
        return;
    }

    NSData *legacyCert = [self readLegacyCryptoObject:@"client.crt"];
    NSData *legacyKey = [self readLegacyCryptoObject:@"client.key"];
    if (legacyCert.length == 0 || legacyKey.length == 0) {
        return;
    }

    Log(LOG_I, @"Migrating client keypair to Keychain");
    SecCertificateRef certRef = [CryptoManager createSecCertificateFromPem:legacyCert];
    SecKeyRef keyRef = [CryptoManager createSecKeyFromPem:legacyKey];
    if (certRef == NULL || keyRef == NULL) {
        Log(LOG_E, @"Failed to parse legacy client keypair for Keychain migration");
        if (certRef != NULL) {
            CFRelease(certRef);
        }
        if (keyRef != NULL) {
            CFRelease(keyRef);
        }
        return;
    }

    BOOL migrated = [KeychainManager writeClientCertificate:certRef privateKey:keyRef];
    CFRelease(certRef);
    CFRelease(keyRef);

    if (migrated) {
        [self deleteLegacyClientKeyPair];
        Log(LOG_I, @"Client keypair migrated to Keychain");
    } else {
        Log(LOG_E, @"Failed to migrate client keypair to Keychain; preserving legacy files");
    }
}

- (BOOL)application:(UIApplication *)application didFinishLaunchingWithOptions:(NSDictionary *)launchOptions {
    LiSetLoggingCallback(liLogMessage);
    [self migrateUniqueIdToKeychain];
    [self migrateClientKeyPairToKeychain];
    // Home screen shortcuts are delivered to SceneDelegate under the UIScene lifecycle
    return YES;
}

- (void)applicationWillResignActive:(UIApplication *)application
{
    // Sent when the application is about to move from active to inactive state. This can occur for certain types of temporary interruptions (such as an incoming phone call or SMS message) or when the user quits the application and it begins the transition to the background state.
    // Use this method to pause ongoing tasks, disable timers, and throttle down OpenGL ES frame rates. Games should use this method to pause the game.
}

- (void)applicationDidEnterBackground:(UIApplication *)application
{
    // Use this method to release shared resources, save user data, invalidate timers, and store enough application state information to restore your application to its current state in case it is terminated later.
    // If your application supports background execution, this method is called instead of applicationWillTerminate: when the user quits.
}

- (void)applicationWillEnterForeground:(UIApplication *)application
{
    // Called as part of the transition from the background to the inactive state; here you can undo many of the changes made on entering the background.
}

- (void)applicationDidBecomeActive:(UIApplication *)application
{
    // Restart any tasks that were paused (or not yet started) while the application was inactive. If the application was previously in the background, optionally refresh the user interface.
}

- (void)applicationWillTerminate:(UIApplication *)application
{
    // Saves changes in the application's managed object context before the application terminates.
    [self saveContext];
}

- (void)saveContext
{
    NSManagedObjectContext *managedObjectContext = [self managedObjectContext];
    if (managedObjectContext != nil) {
        [managedObjectContext performBlock:^{
            if (![managedObjectContext hasChanges]) {
                return;
            }
            NSError *error = nil;
            if (![managedObjectContext save:&error]) {
                Log(LOG_E, @"Critical database error: %@, %@", error, [error userInfo]);
            }
            
#if TARGET_OS_TV
            NSData* dbData = [NSData dataWithContentsOfURL:[[[[NSFileManager defaultManager] URLsForDirectory:NSCachesDirectory inDomains:NSUserDomainMask] lastObject] URLByAppendingPathComponent:DB_NAME]];
            [[NSUserDefaults standardUserDefaults] setObject:dbData forKey:DB_NAME];
#endif
        }];
    }
}

#pragma mark - Core Data stack

// Returns the managed object context for the application.
// If the context doesn't already exist, it is created and bound to the persistent store coordinator for the application.
- (NSManagedObjectContext *)managedObjectContext
{
    if (_managedObjectContext != nil) {
        return _managedObjectContext;
    }
    
    NSPersistentStoreCoordinator *coordinator = [self persistentStoreCoordinator];
    if (coordinator != nil) {
        _managedObjectContext = [[NSManagedObjectContext alloc] initWithConcurrencyType:NSPrivateQueueConcurrencyType];
        [_managedObjectContext setPersistentStoreCoordinator:coordinator];
    }
    return _managedObjectContext;
}

// Returns the managed object model for the application.
// If the model doesn't already exist, it is created from the application's model.
- (NSManagedObjectModel *)managedObjectModel
{
    if (_managedObjectModel != nil) {
        return _managedObjectModel;
    }
    _managedObjectModel = [NSManagedObjectModel mergedModelFromBundles:nil];
    return _managedObjectModel;
}

// Returns the persistent store coordinator for the application.
// If the coordinator doesn't already exist, it is created and the application's store added to it.
- (NSPersistentStoreCoordinator *)persistentStoreCoordinator
{
    if (_persistentStoreCoordinator != nil) {
        return _persistentStoreCoordinator;
    }
    
    NSError *error = nil;
    NSPersistentStoreCoordinator *coordinator = [[NSPersistentStoreCoordinator alloc] initWithManagedObjectModel:[self managedObjectModel]];
    NSDictionary *options = [NSDictionary dictionaryWithObjectsAndKeys:
                             [NSNumber numberWithBool:YES], NSMigratePersistentStoresAutomaticallyOption,
                             [NSNumber numberWithBool:YES], NSInferMappingModelAutomaticallyOption, nil];
    NSString* storeType;
    
#if TARGET_OS_TV
    // Use a binary store for tvOS since we will need exclusive access to the file
    // to serialize into NSUserDefaults.
    storeType = NSBinaryStoreType;
#else
    storeType = NSSQLiteStoreType;
#endif
    
    // We must ensure the persistent store is ready to opened
    [self preparePersistentStore];
    
    if (![coordinator addPersistentStoreWithType:storeType configuration:nil URL:[self getStoreURL] options:options error:&error]) {
        // Log the error
        Log(LOG_E, @"Critical database error: %@, %@", error, [error userInfo]);
        
        // Drop the database and retry once
        [self dropDatabase];
        
        error = nil;
        if (![coordinator addPersistentStoreWithType:storeType configuration:nil URL:[self getStoreURL] options:options error:&error]) {
            Log(LOG_E, @"Critical database error after reset: %@, %@", error, [error userInfo]);
            return nil;
        }
    }
    
    _persistentStoreCoordinator = coordinator;
    return _persistentStoreCoordinator;
}

#pragma mark - Application's Documents directory

// Returns the URL to the application's Documents directory.
- (NSURL *)applicationDocumentsDirectory
{
    return [[[NSFileManager defaultManager] URLsForDirectory:NSDocumentDirectory inDomains:NSUserDomainMask] lastObject];
}

- (void) dropDatabase
{
    // Delete the file on disk
    [[NSFileManager defaultManager] removeItemAtURL:[self getStoreURL] error:nil];
    
#if TARGET_OS_TV
    // Also delete the copy in the NSUserDefaults on tvOS
    [[NSUserDefaults standardUserDefaults] removeObjectForKey:DB_NAME];
#endif
}

- (void) preparePersistentStore
{
#if TARGET_OS_TV
    // On tvOS, we may need to inflate the DB from NSUserDefaults
    NSArray *paths = NSSearchPathForDirectoriesInDomains(NSCachesDirectory, NSUserDomainMask, YES);
    NSString *cacheDirectory = [paths objectAtIndex:0];
    NSString *dbPath = [cacheDirectory stringByAppendingPathComponent:DB_NAME];
    
    // Always prefer the on disk version
    if (![[NSFileManager defaultManager] fileExistsAtPath:dbPath]) {
        // If that is unavailable, inflate it from NSUserDefaults
        NSData* data = [[NSUserDefaults standardUserDefaults] dataForKey:DB_NAME];
        if (data != nil) {
            Log(LOG_I, @"Inflating database from NSUserDefaults");
            [data writeToFile:dbPath atomically:YES];
        }
        else {
            Log(LOG_I, @"No database on disk or in NSUserDefaults");
        }
    }
    else {
        Log(LOG_I, @"Using cached database");
    }
#endif
}

- (NSURL*) getStoreURL {
#if TARGET_OS_TV
    // We use the cache folder to store our database on tvOS
    return [[[[NSFileManager defaultManager] URLsForDirectory:NSCachesDirectory inDomains:NSUserDomainMask] lastObject] URLByAppendingPathComponent:DB_NAME];
#else
    return [[self applicationDocumentsDirectory] URLByAppendingPathComponent:DB_NAME];
#endif
}

@end

@implementation SceneDelegate

- (void)scene:(UIScene *)scene willConnectToSession:(UISceneSession *)session options:(UISceneConnectionOptions *)connectionOptions {
    if (![scene isKindOfClass:[UIWindowScene class]]) {
        return;
    }

    AppDelegate* appDelegate = (AppDelegate*)[UIApplication sharedApplication].delegate;

#if !TARGET_OS_TV
    UIApplicationShortcutItem* shortcut = connectionOptions.shortcutItem;
    if (shortcut != nil) {
        appDelegate.pcUuidToLoad = (NSString*)[shortcut.userInfo objectForKey:@"UUID"];
    }
#endif

    // Load the same storyboard UIKit used before scene adoption (UIMainStoryboardFile,
    // which resolves to the iPad variant on iPad and Main on tvOS)
    NSString* storyboardName = [[NSBundle mainBundle] objectForInfoDictionaryKey:@"UIMainStoryboardFile"];
    UIStoryboard* storyboard = [UIStoryboard storyboardWithName:storyboardName bundle:nil];

    self.window = [[UIWindow alloc] initWithWindowScene:(UIWindowScene*)scene];
    self.window.rootViewController = [storyboard instantiateInitialViewController];

    // Existing code reaches the window through the app delegate
    appDelegate.window = self.window;
    [self.window makeKeyAndVisible];
}

#if !TARGET_OS_TV
- (void)windowScene:(UIWindowScene *)windowScene performActionForShortcutItem:(UIApplicationShortcutItem *)shortcutItem completionHandler:(void (^)(BOOL succeeded))completionHandler {
    AppDelegate* appDelegate = (AppDelegate*)[UIApplication sharedApplication].delegate;
    appDelegate.pcUuidToLoad = (NSString*)[shortcutItem.userInfo objectForKey:@"UUID"];
    appDelegate.shortcutCompletionHandler = completionHandler;
}
#endif

- (void)sceneDidEnterBackground:(UIScene *)scene {
    // applicationWillTerminate: is not reliably called once the scene has been backgrounded
    [(AppDelegate*)[UIApplication sharedApplication].delegate saveContext];
}

@end
