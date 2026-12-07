/*
**	Command & Conquer Generals Zero Hour(tm)
**	Copyright 2025 Electronic Arts Inc.
**
**	This program is free software: you can redistribute it and/or modify
**	it under the terms of the GNU General Public License as published by
**	the Free Software Foundation, either version 3 of the License, or
**	(at your option) any later version.
**
**	This program is distributed in the hope that it will be useful,
**	but WITHOUT ANY WARRANTY; without even the implied warranty of
**	MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
**	GNU General Public License for more details.
**
**	You should have received a copy of the GNU General Public License
**	along with this program.  If not, see <http://www.gnu.org/licenses/>.
*/

// GeneralsX @feature iOS port 07/12/2026 (Ahmed Hasanen) On-screen key bar -- see IOSKeyBar.h.

#import <UIKit/UIKit.h>
#include <SDL3/SDL.h>

#include "IOSKeyBar.h"

static SDL_Window *g_keyBarWindow = nullptr;

static NSString *const kShowKeyBarPref = @"gx_show_keybar";
static NSString *const kKeyBarOpenPref = @"gx_keybar_open";

static void GXSendKey(SDL_Scancode scancode, bool down)
{
	SDL_Event event;
	SDL_zero(event);
	event.type = down ? SDL_EVENT_KEY_DOWN : SDL_EVENT_KEY_UP;
	event.key.timestamp = SDL_GetTicksNS();
	event.key.windowID = g_keyBarWindow ? SDL_GetWindowID(g_keyBarWindow) : 0;
	event.key.scancode = scancode;
	event.key.key = SDL_GetKeyFromScancode(scancode, SDL_KMOD_NONE, false);
	event.key.down = down;
	event.key.repeat = false;
	SDL_PushEvent(&event);
}

// One key on the bar: what it shows and what it sends.
struct GXKeyDef
{
	const char *label;
	SDL_Scancode scancode;
	CGFloat widthScale;
};

enum { GXKeySystemKeyboard = -1 };

static const GXKeyDef kRow1[] = {
	{ "Esc", SDL_SCANCODE_ESCAPE, 1.2 }, { "Ctrl", SDL_SCANCODE_LCTRL, 1.2 },
	{ "Shift", SDL_SCANCODE_LSHIFT, 1.3 }, { "Alt", SDL_SCANCODE_LALT, 1.1 },
	{ "1", SDL_SCANCODE_1, 1 }, { "2", SDL_SCANCODE_2, 1 }, { "3", SDL_SCANCODE_3, 1 },
	{ "4", SDL_SCANCODE_4, 1 }, { "5", SDL_SCANCODE_5, 1 }, { "6", SDL_SCANCODE_6, 1 },
	{ "7", SDL_SCANCODE_7, 1 }, { "8", SDL_SCANCODE_8, 1 }, { "9", SDL_SCANCODE_9, 1 },
	{ "0", SDL_SCANCODE_0, 1 },
};
static const GXKeyDef kRow2[] = {
	{ "Q", SDL_SCANCODE_Q, 1 }, { "W", SDL_SCANCODE_W, 1 }, { "E", SDL_SCANCODE_E, 1 },
	{ "R", SDL_SCANCODE_R, 1 }, { "T", SDL_SCANCODE_T, 1 }, { "A", SDL_SCANCODE_A, 1 },
	{ "S", SDL_SCANCODE_S, 1 }, { "D", SDL_SCANCODE_D, 1 }, { "F", SDL_SCANCODE_F, 1 },
	{ "G", SDL_SCANCODE_G, 1 }, { "H", SDL_SCANCODE_H, 1 }, { "X", SDL_SCANCODE_X, 1 },
	{ "Z", SDL_SCANCODE_Z, 1 }, { "Space", SDL_SCANCODE_SPACE, 1.5 },
	{ "Del", SDL_SCANCODE_DELETE, 1.1 }, { "Enter", SDL_SCANCODE_RETURN, 1.4 },
};
static const GXKeyDef kRow3[] = {
	{ "F1", SDL_SCANCODE_F1, 1 }, { "F2", SDL_SCANCODE_F2, 1 }, { "F3", SDL_SCANCODE_F3, 1 },
	{ "F4", SDL_SCANCODE_F4, 1 }, { "F5", SDL_SCANCODE_F5, 1 }, { "F6", SDL_SCANCODE_F6, 1 },
	{ "F7", SDL_SCANCODE_F7, 1 }, { "F8", SDL_SCANCODE_F8, 1 }, { "F9", SDL_SCANCODE_F9, 1 },
	{ "F10", SDL_SCANCODE_F10, 1.1 }, { "F11", SDL_SCANCODE_F11, 1.1 }, { "F12", SDL_SCANCODE_F12, 1.1 },
	{ "Tab", SDL_SCANCODE_TAB, 1.1 }, { "abc", (SDL_Scancode)GXKeySystemKeyboard, 1.3 },
};

static bool GXIsModifier(SDL_Scancode sc)
{
	return sc == SDL_SCANCODE_LCTRL || sc == SDL_SCANCODE_LSHIFT || sc == SDL_SCANCODE_LALT;
}

// Lets touches through everywhere except on the key bar's own buttons.
@interface GXKeyBarView : UIView
@property(nonatomic, strong) UIButton *toggleButton;
@property(nonatomic, strong) UIStackView *panel;
@property(nonatomic, strong) NSMutableDictionary<NSNumber *, UIButton *> *modifierButtons;
@property(nonatomic, strong) NSMutableSet<NSNumber *> *latched;
@property(nonatomic) CGSize toggleSize;
@end

@implementation GXKeyBarView

- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event
{
	UIView *hit = [super hitTest:point withEvent:event];
	return hit == self ? nil : hit;
}

- (UIButton *)makeButton:(NSString *)title width:(CGFloat)width height:(CGFloat)height
{
	UIButton *button = [UIButton buttonWithType:UIButtonTypeCustom];
	[button setTitle:title forState:UIControlStateNormal];
	[button setTitleColor:UIColor.whiteColor forState:UIControlStateNormal];
	[button setTitleColor:[UIColor colorWithWhite:0.7 alpha:1] forState:UIControlStateHighlighted];
	button.titleLabel.font = [UIFont systemFontOfSize:(title.length > 3 ? 11 : 13) weight:UIFontWeightSemibold];
	button.titleLabel.adjustsFontSizeToFitWidth = YES;
	button.backgroundColor = [UIColor colorWithWhite:0.05 alpha:0.6];
	button.layer.cornerRadius = 6;
	button.layer.borderWidth = 1;
	button.layer.borderColor = [UIColor colorWithWhite:1 alpha:0.25].CGColor;
	button.translatesAutoresizingMaskIntoConstraints = NO;
	[button.widthAnchor constraintEqualToConstant:width].active = YES;
	[button.heightAnchor constraintEqualToConstant:height].active = YES;
	return button;
}

- (UIStackView *)rowWithKeys:(const GXKeyDef *)keys count:(size_t)count unit:(CGFloat)unit height:(CGFloat)height
{
	UIStackView *row = [[UIStackView alloc] init];
	row.axis = UILayoutConstraintAxisHorizontal;
	row.spacing = 3;
	row.alignment = UIStackViewAlignmentCenter;
	for (size_t i = 0; i < count; ++i)
	{
		UIButton *button = [self makeButton:[NSString stringWithUTF8String:keys[i].label]
		                              width:floor(unit * keys[i].widthScale) height:height];
		button.tag = (NSInteger)keys[i].scancode;
		[button addTarget:self action:@selector(keyTapped:) forControlEvents:UIControlEventTouchUpInside];
		if (GXIsModifier(keys[i].scancode))
			self.modifierButtons[@(keys[i].scancode)] = button;
		[row addArrangedSubview:button];
	}
	return row;
}

- (instancetype)initWithFrame:(CGRect)frame
{
	self = [super initWithFrame:frame];
	if (self == nil)
		return nil;
	self.backgroundColor = UIColor.clearColor;
	self.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
	self.modifierButtons = [NSMutableDictionary dictionary];
	self.latched = [NSMutableSet set];

	const bool pad = UIDevice.currentDevice.userInterfaceIdiom == UIUserInterfaceIdiomPad;
	const CGFloat unit = pad ? 44 : 36;
	const CGFloat height = pad ? 38 : 30;

	self.toggleButton = [self makeButton:@"⌨︎" width:(pad ? 52 : 44) height:height];
	[NSLayoutConstraint deactivateConstraints:self.toggleButton.constraints];
	self.toggleButton.translatesAutoresizingMaskIntoConstraints = YES;
	self.toggleSize = CGSizeMake(pad ? 52 : 44, height);
	self.toggleButton.titleLabel.font = [UIFont systemFontOfSize:18];
	[self.toggleButton addTarget:self action:@selector(toggleTapped) forControlEvents:UIControlEventTouchUpInside];
	[self addSubview:self.toggleButton];

	self.panel = [[UIStackView alloc] init];
	self.panel.axis = UILayoutConstraintAxisVertical;
	self.panel.spacing = 3;
	self.panel.alignment = UIStackViewAlignmentTrailing;
	[self.panel addArrangedSubview:[self rowWithKeys:kRow1 count:sizeof(kRow1) / sizeof(kRow1[0]) unit:unit height:height]];
	[self.panel addArrangedSubview:[self rowWithKeys:kRow2 count:sizeof(kRow2) / sizeof(kRow2[0]) unit:unit height:height]];
	[self.panel addArrangedSubview:[self rowWithKeys:kRow3 count:sizeof(kRow3) / sizeof(kRow3[0]) unit:unit height:height]];
	[self addSubview:self.panel];

	self.panel.hidden = ![NSUserDefaults.standardUserDefaults boolForKey:kKeyBarOpenPref];
	return self;
}

- (void)layoutSubviews
{
	[super layoutSubviews];
	const UIEdgeInsets safe = self.safeAreaInsets;
	const CGFloat margin = 6;
	const CGSize toggleSize = self.toggleSize;
	const CGFloat right = self.bounds.size.width - safe.right - margin;
	const CGFloat top = safe.top + margin;
	self.toggleButton.frame = CGRectMake(right - toggleSize.width, top, toggleSize.width, toggleSize.height);

	const CGSize panelSize = [self.panel systemLayoutSizeFittingSize:UILayoutFittingCompressedSize];
	const CGFloat panelRight = right - toggleSize.width - 4;
	CGFloat panelX = panelRight - panelSize.width;
	if (panelX < safe.left + margin)
		panelX = safe.left + margin;
	self.panel.frame = CGRectMake(panelX, top, panelSize.width, panelSize.height);
}

- (void)toggleTapped
{
	self.panel.hidden = !self.panel.hidden;
	[NSUserDefaults.standardUserDefaults setBool:!self.panel.hidden forKey:kKeyBarOpenPref];
	if (self.panel.hidden)
		[self releaseModifiers];
	[self setNeedsLayout];
}

- (void)setModifier:(SDL_Scancode)sc latched:(BOOL)on
{
	UIButton *button = self.modifierButtons[@(sc)];
	if (on)
		[self.latched addObject:@(sc)];
	else
		[self.latched removeObject:@(sc)];
	button.backgroundColor = on ? [UIColor colorWithRed:0.95 green:0.65 blue:0.1 alpha:0.85]
	                            : [UIColor colorWithWhite:0.05 alpha:0.6];
	GXSendKey(sc, on);
}

- (void)releaseModifiers
{
	for (NSNumber *sc in [self.latched allObjects])
		[self setModifier:(SDL_Scancode)sc.intValue latched:NO];
}

- (void)keyTapped:(UIButton *)button
{
	const NSInteger tag = button.tag;
	if (tag == GXKeySystemKeyboard)
	{
		if (g_keyBarWindow == nullptr)
			return;
		if (SDL_TextInputActive(g_keyBarWindow))
			SDL_StopTextInput(g_keyBarWindow);
		else
			SDL_StartTextInput(g_keyBarWindow);
		return;
	}

	const SDL_Scancode sc = (SDL_Scancode)tag;
	if (GXIsModifier(sc))
	{
		[self setModifier:sc latched:![self.latched containsObject:@(sc)]];
		return;
	}

	// Down now, up a moment later, so the game sees the press and the release in different
	// frames like a real key; held modifiers are released after the key (one-shot).
	GXSendKey(sc, true);
	__weak GXKeyBarView *weakSelf = self;
	dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(60 * NSEC_PER_MSEC)), dispatch_get_main_queue(), ^{
		GXSendKey(sc, false);
		dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(40 * NSEC_PER_MSEC)), dispatch_get_main_queue(), ^{
			[weakSelf releaseModifiers];
		});
	});
}

@end

static GXKeyBarView *g_keyBarView = nil;
static NSTimer *g_keyBarFrontTimer = nil;

extern "C" void GX_InstallIOSKeyBar(SDL_Window *window)
{
	if (window == nullptr || g_keyBarView != nil)
		return;
	NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
	if ([defaults objectForKey:kShowKeyBarPref] != nil && ![defaults boolForKey:kShowKeyBarPref])
	{
		fprintf(stderr, "INFO: on-screen key bar switched off in the launcher\n");
		return;
	}

	UIWindow *uiWindow = (__bridge UIWindow *)SDL_GetPointerProperty(SDL_GetWindowProperties(window),
		SDL_PROP_WINDOW_UIKIT_WINDOW_POINTER, nullptr);
	if (uiWindow == nil)
	{
		fprintf(stderr, "WARNING: on-screen key bar: no UIKit window\n");
		return;
	}

	g_keyBarWindow = window;
	g_keyBarView = [[GXKeyBarView alloc] initWithFrame:uiWindow.bounds];
	[uiWindow addSubview:g_keyBarView];
	[uiWindow bringSubviewToFront:g_keyBarView];

	// The game's Metal view is added under the root view controller after this; keep the bar on top
	// in case anything is later added to the window itself.
	g_keyBarFrontTimer = [NSTimer scheduledTimerWithTimeInterval:1.0 repeats:YES block:^(NSTimer *timer) {
		UIView *bar = g_keyBarView;
		UIView *parent = bar.superview;
		if (parent != nil && parent.subviews.lastObject != bar)
			[parent bringSubviewToFront:bar];
	}];
	fprintf(stderr, "INFO: on-screen key bar installed\n");
}
