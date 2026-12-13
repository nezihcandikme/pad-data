# pad-data

Data for the Pad iPad app. Each question lives in `items/<id>/`:

| file | written by | what |
|---|---|---|
| `question.json` | Claude or the app | subject (= folder), `kind` (question / note), topic, title, text, `fig` (drawing primitives), `pages` ([{file,h,v}] page pictures), `h` (paper height) |
| `page-N.jpg`, `page.jpg` | Claude or the app | page pictures (notes, slides, homework), drawn under the ink |
| `solution.drawing` | app | PencilKit ink, in page units (paper width = 1000) |
| `view-N.jpg` | app | pictures of the paper with the ink (1600-unit slices), sent on Done / when leaving a note |
| `work.json` | app | seconds spent, done, final answer |
| `feedback.json` | Claude | `text`, `verdict` (correct / partial / wrong), `red` (red-ink primitives) |

Primitives (page units): `line {p:[x,y,...], lw, dash}`, `arrow {p:[x1,y1,x2,y2]}`, `circle {x,y,r,fill}`,
`dot {x,y}`, `rect {x,y,w,h}`, `text {x,y,t,size}` (x,y = start of baseline),
`axes {x0,x1,y0,y1,ox,oy,xt:[{x,t}],yt:[{y,t}],lx,ly}`. Optional `color: "#rrggbb"`.

The app's source is in `app/Pad.swiftpm` (open it in Swift Playgrounds).
