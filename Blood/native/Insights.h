#pragma once
#import "Board.h"

// All reads are synchronous, from the displayed snapshot.
void showInsight(Board *board,I event,I value,NSRect anchor);
NSString *insightText(Board *board,I event,I value);
void closeInsight(Board *board);
