#import "Headers.h"

#define kChannelsReadHistory -871347913

%hook MTRequest
%property (nonatomic, strong) NSData *fakeData;
%property (nonatomic, strong) NSNumber *functionID;

- (void)setPayload:(NSData *)payload metadata:(id)metadata shortMetadata:(id)shortMetadata responseParser:(id (^)(NSData *))responseParser {

	// Extract the TL constructor only when the payload is large enough.
	if (payload.length < sizeof(int32_t)) {
		%orig;
		return;
	}
	int32_t functionID = 0;
	[payload getBytes:&functionID length:sizeof(functionID)];
	self.functionID = [NSNumber numberWithInt:functionID];

	//customLog(@"Function id: %d", functionID);


	switch (functionID) {
		case kAccountUpdateOnlineStatus:
		   handleOnlineStatus(self, payload);
		   break;
		case kMessagesSetTypingAction:
		   handleSetTyping(self, payload);
		   break;
		case kMessagesReadHistory:
		   handleMessageReadReceipt(self, payload);
		   break;
		case kStoriesReadStories:
		   handleStoriesReadReceipt(self, payload);
		   break;
		case kGetSponsoredMessages:
		   handleGetSponsoredMessages(self, payload);
		   break;
		case kChannelsReadHistory:
		   handleChannelsReadReceipt(self, payload);
		   break;
		default:
		   break;

	}

	BOOL rewriteResponse = [[NSUserDefaults standardUserDefaults] boolForKey:@"disableForwardRestriction"];
	BOOL allowExplicit = FGAllowExplicitContentEnabled();

	id (^hooked_block)(NSData *) = ^id(NSData *inputData) {
		if (!responseParser) return nil;
		NSData *data = inputData;
		if (allowExplicit) {
			NSData *patched = FGPatchExplicitContent(data, functionID);
			if (patched) data = patched;
		}
		if (rewriteResponse) {
			NSNumber *functionIDNumber = [NSNumber numberWithInt:functionID];
			NSData *fuck = [TLParser handleResponse:data functionID:functionIDNumber];
			if (fuck) data = fuck;
		}
		return responseParser(data);
	};

	if (rewriteResponse || allowExplicit) {
		%orig(payload, metadata, shortMetadata, hooked_block);
	} else {
		%orig(payload, metadata, shortMetadata, responseParser);
	}
}

%end


// Manager which handles requests
%hook MTRequestMessageService

- (void)addRequest:(MTRequest *)request {
    if (request.fakeData) {
        BOOL delivered = NO;
        @try {
            id (^parser)(NSData *) = request.responseParser;
            void (^completed)(id, MTRequestResponseInfo *, MTRpcError *) = request.completed;
            if (parser && completed) {
                NSTimeInterval currentTime = [[NSDate date] timeIntervalSince1970];
                MTRequestResponseInfo *info = [[%c(MTRequestResponseInfo) alloc]
                    initWithNetworkType:1 timestamp:currentTime duration:0.045];
                id result = parser(request.fakeData);
                completed(result, info, nil);
                delivered = YES;
            }
        } @catch (NSException *exception) {
            customLog2(@"Exception in MTRequestMessageService hook: %@", exception);
        }
        // A malformed/incomplete request must continue through Telegram's
        // normal transport instead of being silently discarded.
        if (delivered) return;
        request.fakeData = nil;
    }
    %orig;
}

%end
