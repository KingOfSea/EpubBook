//
//  EpubCSS.m
//  EpubBook
//

#import "EpubCSS.h"
#import "GDataXMLNode.h"
#import <math.h>

#pragma mark - 样式

@implementation EpubCSSStyle

- (instancetype)init {
    self = [super init];
    if (self) {
        _textAlign = NSNotFound;
        _textIndent = -1;
        _kern = NAN;
        _widthPercent = -1;
        _heightPercent = -1;
    }
    return self;
}

- (id)copyWithZone:(NSZone *)zone {
    EpubCSSStyle *copy = [[EpubCSSStyle allocWithZone:zone] init];
    copy.fontSize = self.fontSize;
    copy.fontSizeExplicit = self.fontSizeExplicit;
    copy.bold = self.bold;
    copy.boldExplicit = self.boldExplicit;
    copy.italic = self.italic;
    copy.underline = self.underline;
    copy.strikethrough = self.strikethrough;
    copy.fontFamily = self.fontFamily;
    copy.color = self.color;
    copy.textAlign = self.textAlign;
    copy.lineHeight = self.lineHeight;
    copy.textIndent = self.textIndent;
    copy.marginTop = self.marginTop;
    copy.marginBottom = self.marginBottom;
    copy.kern = self.kern;
    copy.width = self.width;
    copy.height = self.height;
    copy.widthPercent = self.widthPercent;
    copy.heightPercent = self.heightPercent;
    copy.display = self.display;
    return copy;
}

@end

#pragma mark - 选择器

@interface EpubCSSCompound : NSObject
@property (nonatomic, copy) NSString *tag;         // nil 表示 *
@property (nonatomic, copy) NSString *identifier;  // #id
@property (nonatomic, copy) NSArray<NSString *> *classes;
@end

@implementation EpubCSSCompound

- (BOOL)matchesElement:(GDataXMLElement *)element {
    if (self.tag.length) {
        NSString *name = element.name.lowercaseString;
        NSRange colon = [name rangeOfString:@":"];
        if (colon.location != NSNotFound) name = [name substringFromIndex:colon.location + 1];
        if (![name isEqualToString:self.tag]) return NO;
    }
    if (self.identifier.length) {
        NSString *value = [[element attributeForName:@"id"] stringValue];
        if (![value isEqualToString:self.identifier]) return NO;
    }
    if (self.classes.count) {
        NSArray<NSString *> *own = [[[element attributeForName:@"class"] stringValue]
                                    componentsSeparatedByCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        for (NSString *cls in self.classes) {
            if (![own containsObject:cls]) return NO;
        }
    }
    return YES;
}

@end

@interface EpubCSSSelector : NSObject
@property (nonatomic, copy) NSArray<EpubCSSCompound *> *parts;  // 从左到右
@property (nonatomic, copy) NSArray<NSNumber *> *childLinks;    // parts[i] 与 parts[i+1] 之间是否为 >
@property (nonatomic, assign) NSInteger specificity;
@end

@implementation EpubCSSSelector

- (BOOL)matchesStack:(NSArray<GDataXMLElement *> *)stack {
    if (stack.count == 0 || self.parts.count == 0) return NO;
    NSInteger index = (NSInteger)stack.count - 1;
    if (![self.parts.lastObject matchesElement:stack[index]]) return NO;
    for (NSInteger p = (NSInteger)self.parts.count - 2; p >= 0; p--) {
        BOOL child = self.childLinks.count > p ? self.childLinks[p].boolValue : NO;
        index--;
        if (index < 0) return NO;
        if (child) {
            if (![self.parts[p] matchesElement:stack[index]]) return NO;
        } else {
            while (index >= 0 && ![self.parts[p] matchesElement:stack[index]]) {
                index--;
            }
            if (index < 0) return NO;
        }
    }
    return YES;
}

@end

@interface EpubCSSRule : NSObject
@property (nonatomic, copy) NSArray<EpubCSSSelector *> *selectors;
@property (nonatomic, copy) NSString *declarations;
@property (nonatomic, assign) NSInteger order;
@property (nonatomic, assign) NSInteger specificity;
@end

@implementation EpubCSSRule
@end

#pragma mark - 解析

static NSString *EpubCSSTrim(NSString *s) {
    return [s stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
}

static BOOL EpubCSSParseSelectorPart(NSString *text, EpubCSSCompound **out) {
    NSString *part = EpubCSSTrim(text);
    if (part.length == 0) return NO;
    // 属性选择器和 :not() 这类不支持的语法直接放弃这条选择器，避免误匹配
    if ([part rangeOfString:@"["].location != NSNotFound) return NO;
    if ([part rangeOfString:@"not("].location != NSNotFound) return NO;

    EpubCSSCompound *compound = [EpubCSSCompound new];
    NSMutableArray<NSString *> *classes = [NSMutableArray array];
    NSMutableString *buf = [NSMutableString string];
    __block BOOL hasTag = NO;

    void (^flush)(void) = ^{
        if (buf.length == 0) return;
        if (!hasTag) {
            compound.tag = [buf lowercaseString];
            hasTag = YES;
        } else {
            [classes addObject:buf.copy];
        }
        [buf setString:@""];
    };

    NSUInteger i = 0;
    while (i < part.length) {
        unichar c = [part characterAtIndex:i];
        if (c == '.' || c == '#') {
            flush();
            NSMutableString *name = [NSMutableString string];
            i++;
            while (i < part.length) {
                unichar d = [part characterAtIndex:i];
                if (d == '.' || d == '#' || d == ':' || d == ' ') break;
                [name appendFormat:@"%C", d];
                i++;
            }
            if (c == '#') compound.identifier = name;
            else if (name.length) [classes addObject:name];
            continue;
        }
        if (c == ':') {
            // 伪类（:first-child、:link 等）忽略条件，只按前半部分匹配
            flush();
            while (i < part.length) {
                unichar d = [part characterAtIndex:i];
                if (d == '.' || d == '#') break;
                i++;
            }
            continue;
        }
        if (c == '*') {
            i++;
            continue;
        }
        [buf appendFormat:@"%C", c];
        i++;
    }
    flush();
    compound.classes = classes;
    *out = compound;
    return YES;
}

static NSArray<EpubCSSSelector *> *EpubCSSParseSelectors(NSString *text) {
    NSMutableArray<EpubCSSSelector *> *selectors = [NSMutableArray array];
    for (NSString *chunk in [text componentsSeparatedByString:@","]) {
        NSMutableArray<EpubCSSCompound *> *parts = [NSMutableArray array];
        NSMutableArray<NSNumber *> *links = [NSMutableArray array];
        NSMutableString *buf = [NSMutableString string];
        BOOL nextIsChild = NO;

        for (NSUInteger i = 0; i < chunk.length; i++) {
            unichar c = [chunk characterAtIndex:i];
            if (c == ' ' || c == '\t' || c == '\n' || c == '\r') {
                if (buf.length) {
                    EpubCSSCompound *part = nil;
                    if (!EpubCSSParseSelectorPart(buf, &part)) { parts = nil; break; }
                    [parts addObject:part];
                    [buf setString:@""];
                }
                continue;
            }
            if (c == '>') {
                if (buf.length) {
                    EpubCSSCompound *part = nil;
                    if (!EpubCSSParseSelectorPart(buf, &part)) { parts = nil; break; }
                    [parts addObject:part];
                    [buf setString:@""];
                }
                nextIsChild = YES;
                continue;
            }
            if (buf.length == 0 && parts.count > 0) {
                [links addObject:@(nextIsChild)];
                nextIsChild = NO;
            }
            [buf appendFormat:@"%C", c];
        }
        if (!parts) continue;
        if (buf.length) {
            EpubCSSCompound *part = nil;
            if (!EpubCSSParseSelectorPart(buf, &part)) continue;
            [parts addObject:part];
        }
        if (parts.count == 0) continue;

        EpubCSSSelector *selector = [EpubCSSSelector new];
        selector.parts = parts;
        selector.childLinks = links;
        NSInteger specificity = 0;
        for (EpubCSSCompound *part in parts) {
            if (part.identifier.length) specificity += 100;
            specificity += 10 * (NSInteger)part.classes.count;
            if (part.tag.length) specificity += 1;
        }
        selector.specificity = specificity;
        [selectors addObject:selector];
    }
    return selectors;
}

@interface EpubCSSStyleSheet ()
@property (nonatomic, strong) NSArray<EpubCSSRule *> *rules;
@end

@implementation EpubCSSStyleSheet

- (instancetype)initWithCSSString:(NSString *)css {
    self = [super init];
    if (self) {
        _rules = [self parseCSS:css ?: @""];
    }
    return self;
}

- (NSString *)stripComments:(NSString *)css {
    NSMutableString *result = [NSMutableString stringWithCapacity:css.length];
    NSUInteger i = 0;
    while (i < css.length) {
        if (i + 1 < css.length && [css characterAtIndex:i] == '/' && [css characterAtIndex:i + 1] == '*') {
            NSRange end = [css rangeOfString:@"*/" options:0 range:NSMakeRange(i + 2, css.length - i - 2)];
            if (end.location == NSNotFound) break;
            i = end.location + 2;
            continue;
        }
        [result appendFormat:@"%C", [css characterAtIndex:i]];
        i++;
    }
    return result;
}

- (NSArray<EpubCSSRule *> *)parseCSS:(NSString *)rawCSS {
    NSString *css = [self stripComments:rawCSS];
    NSMutableArray<EpubCSSRule *> *rules = [NSMutableArray array];
    NSInteger order = 0;
    NSUInteger i = 0;

    while (i < css.length) {
        // 跳过空白
        while (i < css.length && [[NSCharacterSet whitespaceAndNewlineCharacterSet] characterIsMember:[css characterAtIndex:i]]) i++;
        if (i >= css.length) break;

        // 找选择器和 {
        NSRange braceSearch = [css rangeOfString:@"{" options:0 range:NSMakeRange(i, css.length - i)];
        if (braceSearch.location == NSNotFound) break;
        NSString *prelude = EpubCSSTrim([css substringWithRange:NSMakeRange(i, braceSearch.location - i)]);

        // 找配对的 }
        NSUInteger depth = 0;
        NSUInteger end = braceSearch.location;
        BOOL closed = NO;
        for (NSUInteger j = braceSearch.location; j < css.length; j++) {
            unichar c = [css characterAtIndex:j];
            if (c == '{') depth++;
            else if (c == '}') {
                depth--;
                if (depth == 0) { end = j; closed = YES; break; }
            }
        }
        if (!closed) break;
        NSString *body = [css substringWithRange:NSMakeRange(braceSearch.location + 1,
                                                             end - braceSearch.location - 1)];
        i = end + 1;

        if ([prelude hasPrefix:@"@"]) {
            // @media 里的规则照常解析，其它 @ 规则（@font-face、@page 等）跳过
            NSString *lower = prelude.lowercaseString;
            if ([lower hasPrefix:@"@media"]) {
                BOOL appliesToScreen = [lower rangeOfString:@"print"].location == NSNotFound;
                if (appliesToScreen) {
                    NSArray<EpubCSSRule *> *inner = [self parseCSS:body];
                    for (EpubCSSRule *rule in inner) {
                        rule.order = order++;
                    }
                    [rules addObjectsFromArray:inner];
                }
            }
            continue;
        }
        if (prelude.length == 0) continue;

        NSArray<EpubCSSSelector *> *selectors = EpubCSSParseSelectors(prelude);
        if (selectors.count == 0) continue;
        EpubCSSRule *rule = [EpubCSSRule new];
        rule.selectors = selectors;
        rule.declarations = body;
        rule.order = order++;
        NSInteger specificity = 0;
        for (EpubCSSSelector *selector in selectors) {
            specificity = MAX(specificity, selector.specificity);
        }
        rule.specificity = specificity;
        [rules addObject:rule];
    }

    // 层叠：优先级低的先应用，同优先级按出现顺序
    return [rules sortedArrayUsingComparator:^NSComparisonResult(EpubCSSRule *a, EpubCSSRule *b) {
        if (a.specificity != b.specificity) return a.specificity < b.specificity ? NSOrderedAscending : NSOrderedDescending;
        if (a.order != b.order) return a.order < b.order ? NSOrderedAscending : NSOrderedDescending;
        return NSOrderedSame;
    }];
}

#pragma mark 匹配与层叠

- (EpubCSSStyle *)styleForElementStack:(NSArray<GDataXMLElement *> *)stack baseFontSize:(CGFloat)baseFontSize {
    EpubCSSStyle *style = [EpubCSSStyle new];
    style.fontSize = baseFontSize;

    NSMutableArray<GDataXMLElement *> *prefix = [NSMutableArray array];
    for (GDataXMLElement *element in stack) {
        [prefix addObject:element];
        for (EpubCSSRule *rule in self.rules) {
            BOOL matched = NO;
            for (EpubCSSSelector *selector in rule.selectors) {
                if ([selector matchesStack:prefix]) { matched = YES; break; }
            }
            if (matched) [self applyDeclarationString:rule.declarations toStyle:style baseStyle:nil];
        }
        NSString *inlineStyle = [[element attributeForName:@"style"] stringValue];
        if (inlineStyle.length) [self applyDeclarationString:inlineStyle toStyle:style baseStyle:nil];
    }
    return style;
}

#pragma mark 声明

static BOOL EpubCSSIsNumberPrefix(NSString *value, double *out, NSString **unit) {
    NSScanner *scanner = [NSScanner scannerWithString:value];
    double number = 0;
    if (![scanner scanDouble:&number]) return NO;
    *out = number;
    *unit = EpubCSSTrim([value substringFromIndex:MIN(scanner.scanLocation, value.length)]).lowercaseString;
    return YES;
}

/// 把 CSS 长度转成 pt。fontSize 是当前（父级）字号，baseFontSize 对应 1em 的默认值
static CGFloat EpubCSSLength(NSString *value, CGFloat fontSize, CGFloat baseFontSize, BOOL * _Nullable isPercent, double * _Nullable percent) {
    if (isPercent) *isPercent = NO;
    double number = 0;
    NSString *unit = @"";
    if (!EpubCSSIsNumberPrefix(EpubCSSTrim(value), &number, &unit)) return 0;
    CGFloat scale = baseFontSize / 16.0;
    if ([unit isEqualToString:@"px"]) return number * scale;
    if ([unit isEqualToString:@"pt"]) return number * scale;
    if ([unit isEqualToString:@"pc"]) return number * 12 * scale;
    if ([unit isEqualToString:@"in"]) return number * 96 * scale;
    if ([unit isEqualToString:@"cm"]) return number / 2.54 * 96 * scale;
    if ([unit isEqualToString:@"mm"]) return number / 25.4 * 96 * scale;
    if ([unit isEqualToString:@"em"]) return number * fontSize;
    if ([unit isEqualToString:@"rem"]) return number * baseFontSize;
    if ([unit isEqualToString:@"ex"]) return number * fontSize * 0.5;
    if ([unit isEqualToString:@"%"]) {
        if (isPercent) { *isPercent = YES; *percent = number / 100.0; return 0; }
        return 0;
    }
    if (unit.length == 0) return number * scale;
    return 0;
}

static UIColor *EpubCSSColor(NSString *value) {
    NSString *v = EpubCSSTrim(value).lowercaseString;
    if (v.length == 0) return nil;
    if ([v isEqualToString:@"inherit"] || [v isEqualToString:@"initial"]) return nil;
    static NSDictionary<NSString *, NSNumber *> *named;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        named = @{@"black": @0x000000, @"white": @0xffffff, @"red": @0xff0000, @"green": @0x008000,
                  @"blue": @0x0000ff, @"gray": @0x808080, @"grey": @0x808080, @"silver": @0xc0c0c0,
                  @"navy": @0x000080, @"teal": @0x008080, @"purple": @0x800080, @"maroon": @0x800000,
                  @"olive": @0x808000, @"lime": @0x00ff00, @"aqua": @0x00ffff, @"fuchsia": @0xff00ff,
                  @"yellow": @0xffff00, @"orange": @0xffa500, @"brown": @0xa52a2a, @"darkgray": @0xa9a9a9,
                  @"darkgrey": @0xa9a9a9, @"lightgray": @0xd3d3d3, @"lightgrey": @0xd3d3d3,
                  @"dimgray": @0x696969, @"dimgrey": @0x696969, @"crimson": @0xdc143c,
                  @"transparent": @0x000000};
    });
    NSNumber *hex = named[v];
    if (hex) {
        return [UIColor colorWithRed:((hex.unsignedIntValue >> 16) & 0xFF) / 255.0
                               green:((hex.unsignedIntValue >> 8) & 0xFF) / 255.0
                                blue:(hex.unsignedIntValue & 0xFF) / 255.0
                               alpha:[v isEqualToString:@"transparent"] ? 0 : 1];
    }
    if ([v hasPrefix:@"#"]) {
        NSString *hexString = [v substringFromIndex:1];
        if (hexString.length == 3) {
            hexString = [NSString stringWithFormat:@"%C%C%C%C%C%C",
                         [hexString characterAtIndex:0], [hexString characterAtIndex:0],
                         [hexString characterAtIndex:1], [hexString characterAtIndex:1],
                         [hexString characterAtIndex:2], [hexString characterAtIndex:2]];
        }
        if (hexString.length >= 6) {
            unsigned int rgb = 0;
            [[NSScanner scannerWithString:[hexString substringToIndex:6]] scanHexInt:&rgb];
            return [UIColor colorWithRed:((rgb >> 16) & 0xFF) / 255.0
                                   green:((rgb >> 8) & 0xFF) / 255.0
                                    blue:(rgb & 0xFF) / 255.0
                                   alpha:1];
        }
        return nil;
    }
    if ([v hasPrefix:@"rgb"]) {
        NSRange open = [v rangeOfString:@"("];
        NSRange close = [v rangeOfString:@")"];
        if (open.location != NSNotFound && close.location != NSNotFound && close.location > open.location) {
            NSString *inside = [v substringWithRange:NSMakeRange(open.location + 1, close.location - open.location - 1)];
            NSArray<NSString *> *parts = [inside componentsSeparatedByString:@","];
            if (parts.count >= 3) {
                CGFloat r = EpubCSSTrim(parts[0]).floatValue / 255.0;
                CGFloat g = EpubCSSTrim(parts[1]).floatValue / 255.0;
                CGFloat b = EpubCSSTrim(parts[2]).floatValue / 255.0;
                CGFloat a = parts.count >= 4 ? EpubCSSTrim(parts[3]).floatValue : 1;
                return [UIColor colorWithRed:r green:g blue:b alpha:a];
            }
        }
    }
    return nil;
}

- (void)applyDeclarationString:(NSString *)declarations toStyle:(EpubCSSStyle *)style baseStyle:(EpubCSSStyle *)base {
    CGFloat baseFontSize = base ? base.fontSize : style.fontSize;
    if (baseFontSize <= 0) baseFontSize = 17;

    for (NSString *declaration in [declarations componentsSeparatedByString:@";"]) {
        NSRange colon = [declaration rangeOfString:@":"];
        if (colon.location == NSNotFound) continue;
        NSString *property = EpubCSSTrim([declaration substringToIndex:colon.location]).lowercaseString;
        NSString *value = EpubCSSTrim([declaration substringFromIndex:colon.location + 1]);
        if (property.length == 0 || value.length == 0) continue;

        if ([property isEqualToString:@"font-size"]) {
            NSString *v = value.lowercaseString;
            static NSDictionary<NSString *, NSNumber *> *keywords;
            static dispatch_once_t once;
            dispatch_once(&once, ^{
                keywords = @{@"xx-small": @(9.0 / 16), @"x-small": @(10.0 / 16), @"small": @(13.0 / 16),
                             @"medium": @(16.0 / 16), @"large": @(18.0 / 16), @"x-large": @(24.0 / 16),
                             @"xx-large": @(32.0 / 16)};
            });
            NSNumber *factor = keywords[v];
            if (factor) {
                style.fontSize = baseFontSize * factor.doubleValue;
            } else if ([v isEqualToString:@"smaller"]) {
                style.fontSize = style.fontSize * 0.85;
            } else if ([v isEqualToString:@"larger"]) {
                style.fontSize = style.fontSize * 1.2;
            } else {
                BOOL isPercent = NO;
                double percent = 0;
                CGFloat length = EpubCSSLength(v, style.fontSize, baseFontSize, &isPercent, &percent);
                style.fontSize = isPercent ? style.fontSize * percent : length;
            }
            style.fontSizeExplicit = YES;
        } else if ([property isEqualToString:@"font-weight"]) {
            NSString *v = value.lowercaseString;
            if ([v isEqualToString:@"bold"] || [v isEqualToString:@"bolder"]) style.bold = YES;
            else if ([v isEqualToString:@"normal"] || [v isEqualToString:@"lighter"]) style.bold = NO;
            else style.bold = EpubCSSTrim(v).integerValue >= 600;
            style.boldExplicit = YES;
        } else if ([property isEqualToString:@"font-style"]) {
            NSString *v = value.lowercaseString;
            style.italic = [v isEqualToString:@"italic"] || [v isEqualToString:@"oblique"];
        } else if ([property isEqualToString:@"font-family"]) {
            NSString *first = [[value componentsSeparatedByString:@","].firstObject ?: @"" stringByTrimmingCharactersInSet:
                               [NSCharacterSet characterSetWithCharactersInString:@" \t\"'"]];
            if (first.length) style.fontFamily = first;
        } else if ([property isEqualToString:@"font"]) {
            // font: [style] [weight] size[/line-height] family
            NSArray<NSString *> *tokens = [value componentsSeparatedByCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
            NSMutableString *family = [NSMutableString string];
            BOOL sizeFound = NO;
            for (NSString *token in tokens) {
                if (token.length == 0) continue;
                NSString *lower = token.lowercaseString;
                if (!sizeFound && ([lower hasSuffix:@"px"] || [lower hasSuffix:@"pt"] || [lower hasSuffix:@"em"] ||
                                   [lower hasSuffix:@"%"] || [lower rangeOfString:@"/"].location != NSNotFound)) {
                    NSArray<NSString *> *sizeAndLine = [lower componentsSeparatedByString:@"/"];
                    BOOL isPercent = NO;
                    double percent = 0;
                    style.fontSize = EpubCSSLength(sizeAndLine.firstObject, style.fontSize, baseFontSize, &isPercent, &percent);
                    if (isPercent) style.fontSize = baseFontSize * percent;
                    if (sizeAndLine.count > 1) {
                        NSString *lh = sizeAndLine[1];
                        double number = 0;
                        NSString *unit = @"";
                        if (EpubCSSIsNumberPrefix(lh, &number, &unit)) {
                            style.lineHeight = unit.length ? [lh hasSuffix:@"%"] ? style.fontSize * number / 100 : number * style.fontSize
                                                          : style.fontSize * number;
                        }
                    }
                    sizeFound = YES;
                } else if ([lower isEqualToString:@"italic"] || [lower isEqualToString:@"oblique"]) {
                    style.italic = YES;
                } else if ([lower isEqualToString:@"bold"]) {
                    style.bold = YES;
                } else if (sizeFound) {
                    [family appendString:token];
                }
            }
            NSString *name = [family stringByTrimmingCharactersInSet:[NSCharacterSet characterSetWithCharactersInString:@" \t\"',"]];
            if (name.length) style.fontFamily = name;
        } else if ([property isEqualToString:@"color"]) {
            UIColor *color = EpubCSSColor(value);
            if (color) style.color = color;
        } else if ([property isEqualToString:@"text-align"]) {
            NSString *v = value.lowercaseString;
            if ([v isEqualToString:@"left"] || [v isEqualToString:@"start"]) style.textAlign = NSTextAlignmentLeft;
            else if ([v isEqualToString:@"right"] || [v isEqualToString:@"end"]) style.textAlign = NSTextAlignmentRight;
            else if ([v isEqualToString:@"center"]) style.textAlign = NSTextAlignmentCenter;
            else if ([v isEqualToString:@"justify"]) style.textAlign = NSTextAlignmentJustified;
            else if ([v isEqualToString:@"inherit"]) style.textAlign = NSNotFound;
        } else if ([property isEqualToString:@"line-height"]) {
            if ([value.lowercaseString isEqualToString:@"normal"]) {
                style.lineHeight = 0;
            } else {
                double number = 0;
                NSString *unit = @"";
                if (EpubCSSIsNumberPrefix(value, &number, &unit)) {
                    if (unit.length == 0) style.lineHeight = style.fontSize * number;
                    else if ([unit isEqualToString:@"%"]) style.lineHeight = style.fontSize * number / 100;
                    else style.lineHeight = EpubCSSLength(value, style.fontSize, baseFontSize, NULL, NULL);
                }
            }
        } else if ([property isEqualToString:@"text-indent"]) {
            style.textIndent = EpubCSSLength(value, style.fontSize, baseFontSize, NULL, NULL);
        } else if ([property isEqualToString:@"letter-spacing"]) {
            if ([value.lowercaseString isEqualToString:@"normal"]) {
                style.kern = 0;
            } else {
                style.kern = EpubCSSLength(value, style.fontSize, baseFontSize, NULL, NULL);
            }
        } else if ([property isEqualToString:@"text-decoration"] || [property isEqualToString:@"text-decoration-line"]) {
            NSString *v = value.lowercaseString;
            if ([v rangeOfString:@"underline"].location != NSNotFound) style.underline = YES;
            if ([v rangeOfString:@"line-through"].location != NSNotFound) style.strikethrough = YES;
            if ([v isEqualToString:@"none"]) {
                style.underline = NO;
                style.strikethrough = NO;
            }
        } else if ([property isEqualToString:@"display"]) {
            NSString *v = value.lowercaseString;
            if ([v isEqualToString:@"none"]) style.display = EpubCSSDisplayNone;
            else if ([v isEqualToString:@"block"] || [v isEqualToString:@"list-item"] || [v isEqualToString:@"table"]) style.display = EpubCSSDisplayBlock;
            else style.display = EpubCSSDisplayInline;
        } else if ([property isEqualToString:@"margin-top"]) {
            style.marginTop = EpubCSSLength(value, style.fontSize, baseFontSize, NULL, NULL);
        } else if ([property isEqualToString:@"margin-bottom"]) {
            style.marginBottom = EpubCSSLength(value, style.fontSize, baseFontSize, NULL, NULL);
        } else if ([property isEqualToString:@"margin"]) {
            NSArray<NSString *> *parts = [value componentsSeparatedByString:@" "];
            NSMutableArray<NSString *> *values = [NSMutableArray array];
            for (NSString *part in parts) {
                if (EpubCSSTrim(part).length) [values addObject:EpubCSSTrim(part)];
            }
            if (values.count >= 1) {
                style.marginTop = EpubCSSLength(values[0], style.fontSize, baseFontSize, NULL, NULL);
                style.marginBottom = values.count >= 3 ? EpubCSSLength(values[2], style.fontSize, baseFontSize, NULL, NULL)
                                                       : style.marginTop;
            }
        } else if ([property isEqualToString:@"width"] || [property isEqualToString:@"height"]) {
            BOOL isPercent = NO;
            double percent = 0;
            CGFloat length = EpubCSSLength(value, style.fontSize, baseFontSize, &isPercent, &percent);
            BOOL isWidth = [property isEqualToString:@"width"];
            if (isPercent) {
                if (isWidth) style.widthPercent = percent;
                else style.heightPercent = percent;
            } else {
                if (isWidth) style.width = length;
                else style.height = length;
            }
        }
    }
}

@end
