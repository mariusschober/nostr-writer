# On keeping a notebook

A plain paragraph opens the text. It has *emphasis*, **strong words**, ***both at once***, ~~a change of mind~~ and `inline code with <angle> & "quotes"`. Curly quotes “like these”, an em dash, and an ellipsis… stay as they are.
This line follows a soft break and belongs to the same paragraph.  
This one follows a hard break.

Setext heading, second level
----------------------------

A [web link](https://example.com/path?a=1&b=2), a [mail link](mailto:nobody@example.com) and a [dangerous one](javascript:alert(1)). An escaped \*asterisk\* and a backslash \\ survive. A very long address must never run off the page: https://example.com/averyveryveryverylongpathsegmentwithoutanyplacetobreak/averyveryveryverylongpathsegmentwithoutanyplacetobreak/averyveryveryverylongpathsegmentwithoutanyplacetobreak/end

### Third level: lists

1. First item
2. Second item with a nested list
   - A bullet
   - Another bullet
     1. Third depth
     2. Still third depth
3. Third item

   A second paragraph inside the third item, long enough to wrap onto another line so that its indentation can be checked by eye against the number above it.

7. This item continues the count

- [x] Buy paper
- [ ] Fill it

#### Fourth level: quotations

> The first quoted paragraph is an explicit external quotation, marked as such by its author.
>
> > A quotation inside the quotation.
>
> - with a list
> - in it

##### Fifth level: code

```swift
func greet(_ name: String) -> String {
    // Indentation stays, and a line that is much too long for the page wraps around without being cut off at the margin.
	return "Hello, \(name)"
}
```

    indented code
      keeps its spaces

###### Sixth level: a table

| Item | Count | Note |
|:-----|------:|:----:|
| Pens | 3 | blue \| black |
| Notebooks | 12 | **ruled**, with a much longer note that has to wrap inside its cell to stay on the page |
| Ink | 1 | [link](https://example.com) |

* * *

Other scripts
=============

Grüße aus Köln. Café with a combining accent: Café. Ελληνικά, русский, 日本語の文章、한국어, हिन्दी, 👩🏽‍💻 and 🇨🇦.

مرحبا بالعالم، هذا نص عربي يمتد على أكثر من سطر واحد حتى نرى اتجاه الكتابة من اليمين إلى اليسار.

שלום עולם, with English in the middle, וחזרה לעברית.

Footnotes stand at the foot of the page.[^first] A second one is longer.[^second] The first can be used again.[^first]

[^first]: A short note with *emphasis*.
[^second]: A longer note that needs more than one line, because notes in real essays often do, and the page has to make room for it without covering the text above.

![A grey square used as a synthetic picture](images/square.png "Figure 1. A synthetic picture")

An image in a line ![tiny](images/square.png) of text. A missing one: ![This picture is missing](images/missing.png)

![Remote pictures are never fetched](https://example.com/remote.png)

<div onclick="alert(1)">Raw HTML is printed, not run.</div>

The last paragraph ends without a line break.