#pragma once
#import <AppKit/AppKit.h>
@class Board;
NSPanel *integrationPanel(Board *board);
NSString *agentInstructions(void);
NSString *integrationSnippet(NSString *source);
void showIntegrations(Board *board);