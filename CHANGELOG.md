# Changelog

All notable changes to mDone will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/).

## [Unreleased]

### Added
- Choose what mDone opens on. Settings > Startup can start the app on the Projects tab, the Calendar or any one project instead of the Inbox, and on the Mac on a smart list, the Calendar or a project instead of Today (#337).
- Sort by Completed Date. It starts with the task you finished most recently, so a task ticked off by mistake is at the top of the Completed list, ready to reopen. Pick it again for oldest first. Open tasks stay below the finished ones (#322).
- Kanban boards on the Mac. A List/Board switch in a project's toolbar opens it as a board, and each project remembers which you picked. Click a card to see the task beside the board, drag cards within and between columns, or use Move to and Mark Done from a card's menu. Settings > Projects open in now works on the Mac too (#330, #331).
- A Task List widget for the iPhone and iPad Home Screen. In Edit Widget, pick a project, label or saved filter, and each widget keeps its own choice. A project shows its open tasks in the order of its list, a label its open tasks, and a saved filter uses its own filters and order. Tick a task off right on the widget, or tap the widget to open that list in mDone. Without a connection it shows the last list it loaded (#320).
- Custom proxy headers, for a Vikunja server behind something like Cloudflare Access that wants its own headers before it lets a request through. Add them under Advanced on the sign-in screen. They are kept in the Keychain, sent only to your Vikunja server, and used by the widgets too (#319).
- Open mDone on one project from a link or a shortcut. `mdone://project/<id>` opens that project on iPhone, iPad and Mac, where `<id>` is the number in the project's address in the Vikunja web app, and Shortcuts has a new Open Project action. A link to a project that no longer exists just opens the app (#336).
- German (Deutsch) translation of the app, widgets and system permission prompts, contributed by N0C1 (#313).

### Changed
- Single sign-on now finishes through Vikunja's v2 API, like everything else in mDone. Signing in no longer needs the older v1 API (#289).
- Widgets now use an API token of their own instead of sharing your login, so a widget that loses its connection at the wrong moment can no longer sign you out of mDone. The token can only read tasks and tick them off. It appears in Vikunja under Settings > API Tokens as "mDone widgets", and Disconnect removes it. If you sign in with an API token, nothing changes (#323).

### Fixed
- Widgets keep their tasks up to date after you leave the app. Before, they stopped refreshing a few minutes later and kept showing the last tasks they loaded, and ticking a task off on a widget failed. Open mDone once after updating so the widgets can pick up your session.
- A project's board now keeps up with changes: it reloads after a refresh, after you edit a task in its details, and when changes arrive from another device, instead of showing old cards until you reopen it. This applies on iPad too.
- On the Mac, saved filters show their tasks every time you open mDone. The earlier fix only worked the first time you opened the app, and after that they went back to an empty list (#339).

## [1.26.0] - 2026-12-06

### Added
- An All Day switch under a task's due date, on iPhone, iPad and Mac. With it on you pick just the day, and the task shows with no time. Turning it off brings back your default due time to edit (#321).
- Undo a completed task on Mac and iPad. Edit > Undo (Cmd+Z) puts the task back, several completions deep, and on iPad a toast with an Undo button shows for a few seconds after you tick a task. iPhone keeps shake-to-undo (#325).

### Changed
- "End of day" in Settings is now "End of day (no time)". Tasks that get it show the date alone, the same as tasks due at midnight, instead of showing 23:59. They are still due by the end of that day, so they don't show as overdue on the web or in other apps first thing in the morning (#321).
- A due date you add in a task's details now starts at your default due time, not at the minute you switched it on.

### Fixed
- Tasks due at 23:59 and tasks due at 00:00 no longer look different in the task list and widgets: both now show as all-day tasks, with the date and no time (#321).
- On the Mac, a task added from New Task with Due Date switched on now gets the date the picker shows. Before, it was added with no due date unless you changed the date first.

## [1.25.0] - 2026-12-01

### Added
- Task comments. A task's details now show its comments with who wrote each and when, and you can add one, or edit and delete your own, on iPhone, iPad and Mac. Comments use the same formatting as descriptions (**bold**, *italic*, links and lists), and tasks with comments show how many in the list (#2).
- Duplicate a task from its context menu, in task lists and on the board. The copy lands in the same project with the same details, labels and reminders, and both tasks list each other under "Copied From" and "Copied To" (#22).
- Star a task to add it to Favorites, from its context menu or the star at the top of the task. Starred tasks show a star in every list, and the Favorites list gathers them from every project. Favorites are your own: starring a task in a shared project does not change it for anyone else (#16).

### Fixed
- The Favorites list Vikunja adds to your projects now shows your starred tasks. It used to open empty (#16).
- Scheduling a task to the day it is already due, such as "Next Week" on a Sunday for a task due Monday, no longer shows "Something went wrong with that request". Any change that turns out to change nothing is now quietly accepted.

## [1.24.0] - 2026-11-17

### Added
- Signing in to a Vikunja server that uses LDAP or Active Directory is now spelled out on the sign-in screen. When the server signs people in through a directory, the hint under the form says to use the username and password from that directory (#156).

### Changed
- mDone now needs Vikunja 2.5.0 or newer. It has moved to Vikunja's newer v2 API, which servers before 2.4.0 do not have, and 2.4.0 rejects changes to many tasks. Signing in to an older server tells you which version it runs and asks you to update it. If you are already signed in to one, mDone says so each time it opens and in Settings, and cannot sync until the server is updated (#291, #292).
- Changing a task now sends only what you changed. Before, mDone sent the whole task back, so an edit could undo a change made to that task in the web app or another device in the meantime, and anything mDone did not know about the task was at risk. Ticking off a task, in the app, a widget or after being offline, now sends just that it is done (#292).
- Keeping task lists up to date uses far less data and battery. mDone now asks the server a one-line "has anything changed?" question and downloads your tasks only when the answer is yes, where it used to download them all every 15 seconds. It also checks less often while nothing is changing, and less again in Low Power Mode, on cellular or a hotspot, and with Low Data Mode on (#241).

### Fixed
- On the Mac, task lists now keep themselves up to date. Tasks added, changed or completed in the web app or on another device show up within seconds while mDone is in front, every few minutes while its window sits behind other apps, and straight away when you switch back to it. Before, the Mac only caught up when you pressed Refresh (#241).
- Signing in to a Vikunja server that uses LDAP or Active Directory with a wrong password now says the username and password weren't accepted and that the account uses its directory password. It used to show "Something went wrong with that request" (#156).

## [1.23.0] - 2026-11-15

### Added
- mDone now tells you, once, when your server is older than Vikunja 2.5.0, and Settings keeps a note of it. Nothing changes yet, but a future version of mDone will need Vikunja 2.5.0 or newer, so this is early notice to update your server (#290).

### Fixed
- Repeating tasks now show on the calendar on every day they are due, not only on their next one. A daily task appears on each remaining day of the month and a weekly task on each week it falls in, so you can see what is coming. These future occurrences are drawn in a lighter shade with a dashed circle and cannot be ticked off, edited or deleted, because Vikunja keeps a single copy of a repeating task and moves it forward when you complete the real one (#35).
- Monthly repeating tasks are now recognised as repeating. Vikunja records a monthly repeat without an interval, which the app read as "does not repeat", so those tasks showed no repeat marker anywhere (#35).
- Ticking off a task in a widget no longer clears its details. A repeating task used to stop repeating, and any task lost its description, priority, colour and progress. Widgets now keep everything about the task, as completing it in the app already did (#283).

## [1.22.0] - 2026-11-01

### Added
- Share a task as a link. Long-press a task (right-click on the Mac) or use the share button in its details to share or copy a link to it on your Vikunja server, ready to hand to an agent or open in the Vikunja web app.

### Changed
- Refreshing is quicker, most of all with a lot of tasks or a server far away. mDone now asks the server for your tasks, projects and labels at the same time instead of one after another, and the spinner goes away as soon as your lists are up to date (#276).

### Fixed
- On the Mac, saved filters and My Open Tasks show their tasks again. They used to open as an empty list, although the same filter worked on iPhone and iPad (#278).
- Editing a description written in the Vikunja web app no longer shows raw HTML. The editor now shows readable text with simple formatting: **bold**, *italic*, [links](https://example.com), bullets, numbered lists and `- [ ]` checklists, and saving keeps them as formatting and checkboxes in the web app. A description with formatting mDone cannot edit, such as a table or an image, still opens as HTML so nothing in it is lost (#277).

## [1.21.0] - 2026-10-23

### Added
- Team features, off by default: turn them on in Settings > Teams if you share Vikunja projects with other people. Each task shows who it is assigned to, you can assign people when adding a task or from a task's details, and the advanced filter gains Assigned to me. With the setting off, mDone looks and works exactly as before (#272).
- Widgets on the Mac. Add Today's Tasks, Upcoming and Quick Add to your desktop or Notification Centre, in the same sizes as on iPhone and iPad. Tick tasks off right from the widget, and Add Task opens the new task sheet in mDone (#240).

### Fixed
- Completing, rescheduling or editing a task in mDone no longer unassigns everyone from it. Vikunja drops any assignee a task update leaves out, so changes made in mDone used to quietly remove assignees set in the web app.

## [1.20.0] - 2026-10-16

### Added
- Focus Run on iPhone and iPad: long-press a task in the Inbox (or any list) and choose Start Focus Run, or pick Focus Run from Here in the task's details. When you tick the task off, the next task in the list comes up in focus straight away, until the list runs out or you end the run. Skip moves on without completing, the focus screen shows what is up next and how many are left, and a finished run tells you how many tasks you got through. Plain Start Focus still focuses on a single task.
- On iPhone and iPad, an open list now keeps itself up to date. Tasks added, edited, completed or deleted in another Vikunja app, or by server automation, show up in the Inbox, a project or a saved filter within about 15 seconds, without pulling to refresh or leaving the list. It pauses while you are editing a task, typing, or offline (#241).

### Fixed
- The Inbox's advanced filter now behaves. Filtering by Status: Done shows your completed tasks instead of "All done!", reopening the filter shows what you applied, Reset brings back every task (it used to leave some out until the next refresh), and a filter stays in place when the list refreshes instead of quietly switching off while the icon still showed it on. Opening the filter and tapping Apply without changing anything no longer counts as filtering.
- Clearing a search in the Inbox brings your full list back straight away; it used to keep showing only the search results until the next refresh. Search now also matches task descriptions and works offline.
- On the Mac, the filter chips, search and advanced filter now narrow the Inbox too. The Inbox used to show the same sections whatever was selected.
- Completing a repeating task you are focusing on now ends that focus session. Vikunja moves a repeating task to its next date instead of marking it done, so focus used to carry on as if nothing had happened.
- A task you add to a project sorted Manually now appears at the top of the list straight away, where the Vikunja web app shows it. It used to appear at the bottom and then jump to the top on the next refresh (#232).
- Kanban boards now show completed tasks, so a Done column holds the same cards as in the Vikunja web app instead of saying "No tasks". Completed cards are struck through with a green tick, and each column's count includes them (#238).
- A reminder set for a specific time now stays at that time. After saving, it used to show as "At time of due date" and notify you at the due time instead, so a custom reminder looked like it had been replaced. Reminders set relative to a task's start or end date now also notify at the right time (#242).

## [1.19.0] - 2026-09-24

### Added
- Smart parsing in the quick-add bar, off by default: turn it on in Settings > Tasks. Type "Buy milk tomorrow at 5pm +Home !2 *shopping" and mDone adds "Buy milk" to Home, due tomorrow at 5:00 PM, priority 2, labelled shopping. Each part shows as a chip under the field before you add the task; tap its X to keep those words in the title instead (#215).
- Smart parsing now also works in the Mac's New Task window, where it fills the project, due date and priority controls as you type, and in Siri and Shortcuts, where it reads a date, project, priority and labels out of what you say. A date you set explicitly in the Shortcuts action is never overridden (#215).
- Smart parsing understands Chinese dates: 今天, 明天, 后天, 今晚, 下周, 下个月, 周一 to 周日, and times like 明天下午3点 (#215).

## [1.18.0] - 2026-09-20

### Added
- Simplified Chinese (简体中文) translation of the app, widgets and system permission prompts, contributed by somnus0917 (#163)
- Settings > Tasks > "Default project" picks where a task goes when you add it from the Inbox, through Siri, or with the Mac's New Task window. "Inbox adds tasks due" sets whether a task typed into the Inbox is due today, tomorrow or not at all (#210).

### Fixed
- Projects with no color assigned now show a hollow marker in the Projects tab and the Mac sidebar, instead of a filled blue dot that made them indistinguishable from projects you had deliberately colored blue. A color the server sends in a format mDone cannot read is treated the same way, rather than drawn as a gray dot (#211).
- Tasks added from the Inbox now go to your project named Inbox, not whichever project happened to be listed first. If you have no project by that name they still go to the first one, and the new "Default project" setting overrides both (#210).
- The calendar month view now shows each event dot in its own calendar's color instead of the same green for every calendar, so days with events from different calendars are easy to tell apart at a glance (#212)
- A saved filter opened from the Projects tab now shows its matching tasks in the standard list view, not just on its board. The list view was checking each task's real project instead of the filter's results, so it always came back empty (#209).

## [1.17.0] - 2026-09-13

### Added
- Checklists written inside a task's description now work in mDone. Vikunja's web editor lets you put a list of checkboxes in a description, for the steps of a task that is not one and done. Those used to show up as plain bullets with no sign of what was ticked. The description preview now shows each item with a checkbox you can tap to tick or untick, saved straight away as in the web app, with a "2 of 3 done" line and progress bar above it. Task rows and Kanban cards carry a matching count. Works on iPhone, iPad and Mac. Checkboxes in a repeating task still reset when the task is marked done, since that is the server's doing (#200).

### Fixed
- Ticking a checklist item that the server then refuses to save no longer leaves the box ticked. The checkbox and the "n of m done" line go back to how they were, and the usual error message explains why, so a tick you can see is a tick that was saved (#204).

## [1.16.0] - 2026-09-11

### Added
- Labels can now be added to and removed from a task. The task's Labels section has an "Add Labels" button ("Edit Labels" once it has some) that opens a picker listing every label on your server: tap one to put it on the task, tap again to take it off, and each change is saved as you make it. Type a name that does not exist yet to create it, pick a colour, and it goes straight onto the task. Works in the task sheet on iPhone, the side panel on iPad and the detail view on Mac (#4).
- Projects now open in the view you left them in. Switching a project to its board used to last only until you left the screen, so anyone who works on a board had to switch again on every visit. The choice is now remembered per project, and Settings > Projects > "Projects open in" sets what a project you have never switched opens in (#184).
- Sort a project by "Manual" to put its tasks in whatever order you like. Drag the handle on a row to move it, on iPhone, iPad and Mac. The order is the same one Vikunja's web app shows, so a list you arrange in one place looks the same in the other, and it does not touch due dates: a task due tomorrow can sit below one due next month if that is how you want it. The sort you pick is remembered per project, and the Inbox keeps its date sections (#183).
- Drag cards up and down a Kanban column, or into another column, to reorder them. Drop a card on the top half of another card to put it above, on the bottom half to put it below, or on empty space in a column to add it at the end. "Move to" in a card's menu still reaches columns that are off screen. Boards whose columns are filled by filters cannot be rearranged, as in the web app (#183).
- You can now sign in with a username and password on an account that has two-factor authentication turned on. If your server supports two-factor, the login screen shows a "Two-factor code" field beside the password; leave it empty if your account does not use one. If a sign-in is refused because a code is needed, the field appears and tells you so, and a wrong or expired code says that rather than a generic error. Previously such accounts could only use an API token or single sign-on (#179).

### Changed
- The sort menu remembers your choice for each project and for the Inbox, instead of going back to "Due Date" every time you open the list (#183).
- The login screen's note about API tokens no longer claims they cannot reorder tasks. A token created with every permission can do everything mDone does. The note now explains the real difference: a token can be revoked on its own without changing your password, and needs every permission when you create it (#179).
- A wrong username or password now says so, instead of "Something went wrong with that request" (#179).
- On iPad, tapping a task now opens it in a panel beside the list instead of a sheet, so you can work through tasks without covering the list. The panel appears whenever the window is wide enough, including in Split View and Stage Manager, and hands back to the sheet when it is not. Escape cancels and Cmd-S saves from a hardware keyboard, and Kanban cards lift under a trackpad pointer (#34).

### Fixed
- Moving a task to another project now shows it in that project's manual order straight away. It used to sit at the bottom of the list until you left the project and came back (#185).
- Dragging a task to a new place in a project list no longer snaps back. The move was saved on the server but the list kept sorting by due date, so it never showed. Drag handles now appear only when the list is sorted by "Manual", where the order you make is the order you see. The Inbox's date sections, which span every project, no longer offer a drag that could not be shown (#183).
- Signing in with single sign-on on a Mac no longer crashes the app the moment your identity provider hands back to it. macOS delivers the sign-in result on a background thread, and mDone insisted it was on the main one, which brought the app down on macOS 26 before the account could be added. The result is now passed to the main thread first (#182).
- Signing in with an API token that was created without some permissions no longer throws you back to the login screen. Vikunja answers a missing permission with the same status it uses for a revoked token, and mDone used to take it as a revoked token, so a token without the notifications permission was logged out the moment the app opened. The app now checks whether the token still works before ending the session, keeps you signed in, and tells you which action the token cannot do so you can create one with more permissions (#178).

## [1.15.0] - 2026-09-03

### Added
- Groundwork for translating mDone. All of the app's text now lives in string catalogs, so a language can be added without any code changes. No translations ship yet; Simplified Chinese is next (#163).
- Add tasks by voice with Siri, hands-free. Say "Add a task in mDone" and Siri asks what the task is, adds it, and reads back where it went, all without opening the app. It works wherever Siri does, including in the car over CarPlay, on AirPods and on Apple Watch. Name a project with "Add a task to Home in mDone". If you have no connection the task is kept and sent when you reconnect. The phrase that used to open the app with the quick-add bar is now "Quick add a task in mDone". Tasks added this way are due today at your default due time (6:00 PM unless you have changed it), and Siri reads the due date back to you. Settings > Tasks > "Siri adds tasks due" switches that to tomorrow or to no due date.

### Fixed
- Notifications you have already read stay read. Every restart used to bring back the unread badge and mark every notification unread again, because the app looked for a "read" field that Vikunja does not send. It now reads the state from the server's read timestamp, and marking a notification read in mDone sends the flag the server needs to record it (#165).
- A damaged local database no longer crashes the app on every launch. mDone used to stop dead if its offline database could not be opened, for instance after a failed upgrade, and the only fix was deleting and reinstalling the app, which threw away any edits you had made offline. It now rescues your unsynced changes and focus history, rebuilds the cached copy of your tasks from the server, and tells you it has done so (#155).

## [1.14.0] - 2026-08-21

### Added
- On iPad the tab bar can now expand into a sidebar, making better use of the larger screen (#34).
- Hardware keyboard shortcuts on iPhone and iPad: Cmd-N new task, Cmd-R refresh, and Cmd-1 to Cmd-4 to switch sections. Hold Cmd to see them listed (#34).
- You can now sign in with single sign-on. If your Vikunja is set up with an OIDC provider such as Authelia, Keycloak or Authentik, the login screen offers a "Continue with ..." button for it. Sign-in happens in the system browser, so you can see the real address of the page you are typing your password into, and the app never sees it (#153).
- The login screen now adapts to your server. If your server has username and password login turned off, those fields are hidden rather than shown and then failing with "Not Found" (#153).
- You can now edit tasks while offline. Completing a task, rescheduling it, changing its progress, editing its details or deleting it all take effect straight away and sync when you reconnect. Rows with changes still waiting show a "Not synced" marker, and the offline banner tells you how many are queued. Previously these actions did nothing for several seconds, then failed with an error that faded away (#146).
- Queued changes are merged rather than replayed blindly. When your change reaches the server, only the fields you actually edited are applied, so an edit made offline no longer overwrites something you or someone else changed elsewhere in the meantime (#146).
- If a queued change can never be delivered, for example because the task was deleted elsewhere, the app now tells you which change it was and why, instead of dropping it silently (#146).

### Fixed
- Actions that genuinely need a connection, such as creating a task or a project, now say so immediately instead of spending several seconds retrying first (#146).
- Completing a task now preserves its colour and favourite status too. 1.12.2 stopped the description, priority and progress being cleared; Vikunja resets these two the same way, so every task update now carries them as well (#147).

## [1.12.2] - 2026-08-12

### Fixed
- Completing a task no longer wipes its description, priority and progress. Vikunja replaces a task wholesale on every update, so ticking a task off, postponing it, rescheduling it or dragging its progress bar silently cleared the fields the app did not resend. Those fields are now carried through on every task update (#147).
- Offline mode now actually works. Opening the app without a reachable server used to sit on a loading spinner and then show an empty list claiming "All done!", because your tasks were never being saved to the offline cache and the cache was never read back. Your tasks, projects and labels are now saved on every successful sync and appear instantly on launch, before any network call, so the app is usable offline (#144).
- When the device is offline the app no longer fires requests it can only lose, so there is no wait before your cached tasks appear (#144).
- A server that cannot be reached now shows "You're offline. Showing your last synced tasks." and a clear "can't reach the server" message, instead of a generic error and a misleading empty list. This covers the case where Wi-Fi is working but your Vikunja is not reachable, for example over a VPN that is down (#144).
- Requests now time out after 20 seconds instead of 60. On a network that drops packets rather than refusing the connection, the app could sit on a spinner for minutes before giving up (#144).

## [1.12.0] - 2026-08-10

### Fixed
- Kanban columns now show every card. A column holding more than 50 tasks stopped at 50, with nothing on the board to say the rest existed. Project lists are ordered correctly all the way down too: tasks past the 50th used to collect at the bottom instead of sitting in their proper place (#141).
- All of your projects and labels now load, not just the first 50. The app only ever asked the server for one page, so anyone with more than 50 projects lost the rest everywhere: sidebar, project pickers, favourites and sync, with no error to explain why. Raising the page size would not have helped, since Vikunja caps it server-side, so the app now walks through every page (#139).

### Added
- You can now set optional start and end dates from a task's detail view on iPhone and Mac. Tasks spanning several days appear on every included day in the calendar while their due date remains an additional occurrence, and synchronized ranges remain available from the offline cache (#17).

## [1.11.0] - 2026-08-02

### Added
- You can now hide all-day calendar events: Settings > Calendar > **Show all-day events**. Turn it off to keep day-long events out of the Calendar and Today views. It stays on by default, so nothing changes unless you flip it (#133).

### Fixed
- The Kanban board now shows your tasks again. Columns loaded but sat empty on current Vikunja servers (v0.24 and later, including 2.x) because the app still read tasks from an endpoint that stopped including them; the board now loads columns and cards the way modern Vikunja expects (#130).

## [1.10.0] - 2026-07-23

### Added
- **Subtasks**: tasks with subtasks now show them indented underneath in every list (Inbox sections, project lists, and the Mac task list), with a "2/5" progress badge on the parent row showing how many are done. Checking a subtask off updates the parent's count immediately (#1).
- Manage subtasks from a task's detail view: add a new subtask by typing its title, or tap "Link Existing Task" to pick any open task (searchable, from any project, with each task's project shown) and make it a subtask. Check subtasks off or unlink them (unlinking never deletes the task). Tasks that are subtasks also show their parent, and any other relations created in Vikunja (Blocked By, Precedes, Duplicates, …) are listed and can be removed (#1).

### Fixed
- Rescheduling a task via the long-press "Schedule" menu no longer drops it from the **Current** section until the next refresh (the same server-response quirk fixed for other edits in 1.7.0).

## [1.9.0] - 2026-07-20

### Added
- You can now choose how big tasks appear in your lists: Settings > Appearance > **Task row size** offers Compact, Standard, and Large. Compact shrinks the text and tightens the rows so more tasks fit on screen, Large makes them easier to read, and Standard keeps the app's original look (and stays the default). Applies to the Inbox, project lists, the calendar's day list, and the Mac task list, matching the size options the widgets already offer (#122).
- "Quick Add Task" is now a proper App Shortcut: it appears automatically in the Shortcuts app, can be run by voice with Siri ("Add a task in mDone"), and works on Mac as well as iPhone.

### Fixed
- The "Quick Add Task" action in the Shortcuts app now works. It opens mDone with the quick-add bar focused and ready to type. Previously the action always failed with "an internal error occurred" because it ran from the widget extension instead of the app (#121).

### Removed
- The "Open Task" action no longer appears in the Shortcuts app. It never worked (it failed with the same internal error as Quick Add Task) and offered no way to pick a task, so it has been removed rather than left broken.

## [1.8.0] - 2026-07-13

### Added
- Projects now display as a hierarchy: sub-projects nest under their parent with an indent and an expand/collapse chevron, matching Vikunja's folder structure on the web. Both the iPhone project list and the Mac sidebar are sorted by each project's position (then name), so the ordering is stable instead of showing sub-projects jumbled at the top. Collapsed projects stay collapsed across app launches (#118).
- You can now build and rearrange that hierarchy from the app: pick a **Parent Project** when creating or editing a project, and **Move to…** a project under a different parent (or back to the top level) from its right-click / long-press menu. Options that would create a loop (moving a project under itself or one of its own sub-projects) are hidden (#118).
- Tasks now show the color you assign them in Vikunja. Each colored task tints its leading accent bar and completion circle with its hex color, so color-coded contexts (work, personal, clients) are visible at a glance in every list. Uncolored tasks are unchanged (#112).
- Long-press (or right-click) a task and pick "Schedule" to reschedule it to Today, Tomorrow, Later This Week, Next Week, or Next Month. These set an absolute due date (they ignore the task's current date, unlike the +24h swipe), and "Next Week" follows your "Start week on" preference (#67).

### Fixed
- The Vikunja API token shared with the widgets is now stored in the Keychain instead of the app group preferences, where it sat in cleartext on disk. Existing installs migrate automatically the next time the app or a widget runs, and the old cleartext copy is removed.
- Editing a sub-project (renaming it, changing its color, toggling favorite) no longer risks moving it back to the top level; the app now always sends the project's parent along with the edit (#118).

## [1.7.0] - 2026-06

### Added
- **Board view**: projects with a Kanban view now offer a board layout on iPhone. Switch between the list and the board with the toolbar button on a project. The board shows one column per Kanban bucket with each task as a card, and you can move a task to another column from its long-press menu (#55).
- **Current tasks**: mark a long-running task as "Current" to pin it to a dedicated section at the top of your Inbox, above Today, so slow-burn projects stay top of mind instead of sinking out of view. Each Current task shows a progress bar you can update (from its detail view, or quickly via the right-click / long-press menu), and an "Idle" badge appears when a Current task hasn't been touched for a while. Set how many idle days trigger the badge in Settings under "Current Tasks". Mark or unmark a task as Current from its context menu or detail view, on both iPhone and Mac.

### Fixed
- A task no longer briefly disappears from the **Current** section when you change its progress (or otherwise edit it). The task stayed gone until the next refresh because the server's update response omits labels; the app now keeps the task's labels through an edit.

## [1.6.2] - 2026-06-08

### Fixed
- The in-app "Buy Me a Coffee" support link now opens the correct page. The previous link pointed to a page that no longer exists.

## [1.6.1] - 2026-06-06

### Fixed
- Widget: the Today's Tasks and Upcoming widgets no longer let their header drift off the top (or clip the bottom rows) when there are more tasks than fit. This was most noticeable with larger text sizes. The header now stays pinned in place, the visible rows always fit the widget, and a "+N more" count fills the last line (#99).

## [1.6.0] - 2026-06-03

### Added
- Settings → Tasks → "Calm Mode" (off by default). When on, overdue tasks aren't singled out: no red due dates, no separate "Overdue" list or counts, and no red highlight in the widgets. Overdue tasks simply appear in Today alongside everything else, in the app and on widgets (#68).

## [1.5.0] - 2026-06-01

### Added
- Create, edit, archive, and delete projects directly in mDone — no more switching to the Vikunja web app. Tap **+** on the Projects tab (iOS) or next to "Projects" in the sidebar (macOS, ⌘⇧N) to add a project with a title, description, color, and favorite flag. Swipe or right-click any project to edit, archive, or delete it. Deleting warns that it permanently removes the project and all of its tasks (and any sub-projects) and offers to archive instead; archived projects move to a new **Archived** view where you can restore or permanently delete them (#92).

## [1.4.1] - 2026-06-01

### Added
- Settings → "About mDone" opens an About screen (iPhone and Mac) with the app version, a link to report bugs or request features, a link to the source on GitHub, and ways to support development (GitHub Sponsors and Buy Me a Coffee).

## [1.4.0] - 2026-05-29

### Added
- Shake your iPhone right after completing a task to undo it. mDone shows a confirmation prompt naming the task ("Undo completing "…"?") so an accidental shake never silently reverses anything, and only the most recent completion can be undone (#82).

## [1.3.1] - 2026-05-24

### Added
- Settings → Calendar → "Calendars in mDone" lets you choose which device calendars contribute events to mDone's Calendar and Today views. Turn off shared family or work calendars you don't want cluttering your task context; new calendars show by default until you hide them (#69).
- Settings → Tasks: "Default due time" picks the time of day applied to tasks you add to Today without typing a time (9 AM / noon / 5 PM / 6 PM / 9 PM / End of day). Defaults to 6 PM, matching Vikunja's web client (#81).

### Fixed
- Quick-adding a task on the Today list no longer makes it instantly overdue. Tasks added without an explicit time now use the configured default due time (6 PM by default) instead of midnight (#81).
- Date-only tasks (existing ones synced from Vikunja's web client at 00:00, or any task where the time wasn't specified) no longer render with the red overdue style on the day they're due. They count as overdue only after the end of that day, matching how a paper diary works (#81).
- Logging in with a Vikunja username and password no longer kicks you out after ~10 minutes. mDone now uses Vikunja 2.0's refresh-token cookie to renew your session in the background and only sends you back to the login screen if the refresh itself fails (#80). When that does happen, your server URL stays prefilled so you only have to re-enter your password.

### Fixed
- Edits to a task's description (and other fields) now appear immediately. Previously the task detail sheet would still show the old value until the app was force-quit and reopened, because `VTask` equality only compared by ID — SwiftUI saw "no change" and skipped re-rendering. The local SwiftData cache is also now written on every task mutation, so cold launches see the latest data even before the first refresh completes (#84).

## [1.3.0] - 2026-05-17

### Added
- Optional estimated duration for tasks. Add a quick estimate (15m / 30m / 1h / 2h / 4h presets, or a custom hours+minutes value) when creating a task in the Quick Add bar or later from the task detail screen (iOS and macOS). The estimate is stored inside the task's Vikunja description as an `<!-- mdone:estimate=N -->` marker, so AI agents and other API clients can read and set it directly without any mDone-specific endpoint. mDone hides the marker from previews and editors.
- As you type a new task title, mDone can suggest an estimate from how long similar tasks you've focused on actually took ("Similar tasks took ~25m"). The hint is offline, never auto-fills, and only fills the field if you tap it.
- Task detail screen shows total focus time and session count for tasks you've used the Focus Timer on (#61).
- Focus History Sync (Settings → iOS only): configure a focus-service URL and bearer token to sync completed focus sessions to your homelab service for cross-task analysis (#62). Blank URL keeps everything on-device. Pre-existing focus history is backfilled on first activation.
- Widget customisation: long-press the Today's Tasks or Upcoming widget and tap Edit Widget to choose font size (Compact / Standard / Large), pick what to show (Today + Overdue / Today only / Overdue only), toggle the tap-to-complete button, and toggle the "+" Add Task shortcut (#66).
- Small (1×1) and Extra Large (iPad) layouts for the Today's Tasks and Upcoming widgets (#66).
- "+" Add Task shortcut in the Today's Tasks and Upcoming widget headers — opens the app on the Inbox tab with the "Add a task…" field already focused so you can start typing immediately (#66). The Quick Add widget's tap behaviour follows the same flow.
- Settings → Appearance: "Start week on" lets you override the calendar's first day (System / Sunday / Monday / Saturday) (#60).

### Changed
- "Due This Week" filter chip is now labelled "Due in 7 Days" to match its actual behaviour (a rolling 7-day window from now).

### Fixed
- Widget: tasks whose due time has passed but were due today no longer appear twice — once in the overdue (red) section and once in the today list (#64).
- Widget: the "Today" header no longer creeps off the top of the medium widget when several tasks are showing — visible row counts are now tuned per widget size, and accessibility text sizes are capped so the layout stays inside the widget canvas (#66).
- Settings now displays the actual app version and build number instead of a hardcoded "1.0.0" (#65).
- Swiping a task left for +24h now updates the displayed due date instantly instead of waiting for the server to respond.
- Calendar: weekday header row (Mon/Tue/…) now correctly rotates to match the configured first day of the week (#60).
- Advanced Filter: applying a date range of Today / This Week / This Month no longer fails with "Something went wrong with that request" — the filter is now sent as an absolute date instead of a relative expression that the server mis-parsed.

## [1.1.2] - 2026-05-13

### Added
- Sort tasks by due date, priority, or title with ascending/descending toggle on iOS and macOS (#48)
- Expanded unit test coverage for APIClient, TaskService, ProjectService, and SyncService
- MockURLProtocol test helper for network request testing without real API calls
- Tests for network error handling, token expiry, pagination, date decoding edge cases
- Tests for all VTask computed properties (isOverdue, isDueToday, isDueTomorrow, isDueThisWeek, repeatDescription)
- Tests for cached model round-trips, updates, and label preservation
- Automatic retry with exponential backoff for transient API failures (timeouts, rate limits, server errors)

### Changed
- Error messages are now user-friendly with clear guidance instead of technical details
- Added error banner component that displays contextual icons, recovery suggestions, and retry actions
- Network, auth, and server errors are mapped to actionable messages (e.g., "You're offline. Your changes will sync when you're back online.")

### Fixed
- Task descriptions created in Vikunja's web UI now render as formatted text (lists, links, bold) instead of raw HTML markup; description preview is shown by default when a description is present (#56)
- Crash when opening a project whose tasks have duplicate `task_positions` rows on the Vikunja server; the duplicates are now ignored on the client (#54)
- macOS: Clicking a task in the Inbox now opens the detail view
- iOS: App no longer drops server connections when briefly switching to another app; in-flight requests now finish in the background (#49)
- App automatically refreshes data when returning to the foreground
- macOS: Calendar permission prompt now appears immediately after login instead of only when navigating to the Calendar tab
- Improved calendar privacy purpose string with a specific usage example per App Store guidelines
- macOS: Added missing calendars entitlement required for App Store sandbox compliance
- VoiceOver accessibility across all screens: added descriptive labels to interactive controls, task rows, calendar cells, focus timer, and notification bell
- Added accessibility grouping to task rows, project rows, notification rows, and empty states so VoiceOver reads them as coherent elements
- Added header traits to section headers and calendar month title
- Marked decorative elements (priority color bars, status dots, icons) as hidden from accessibility
- Replaced hardcoded font sizes with @ScaledMetric for Dynamic Type support in focus timer, empty states, and setup screen
- Replaced hardcoded notification badge font size with semantic .caption2 for Dynamic Type scaling
- Added toggle trait to task completion checkbox buttons
- Added selected trait to active filter chips and calendar day cells

## [1.1.0] - 2026-03-23

### Added
- Calendar integration: device calendar events shown alongside tasks in Inbox and Calendar views via EventKit
- Calendar events appear in the Calendar tab with colored accent bars, time ranges, and calendar names
- Calendar grid shows green dots on days with events
- macOS sidebar shows today's calendar event count badge
- Task list sections: Overdue, Today, Tomorrow, This Week, Upcoming, No Date
- Tasks added from Inbox default to today's due date
- Postpone +24h swipe action on task rows

### Changed
- Inbox uses compact inline navigation title to reduce wasted vertical space

### Fixed
- Project task cache staleness
- Live Activity black screen and switch race condition
- Hardcoded test credentials removed from screenshot tests (now uses .env.screenshot)

## [1.0.0] - 2026-03-15

### Added
- Native iOS and macOS app for Vikunja task management
- Home screen and lock screen widgets
- Repeating task support
- Search, offline sync, and drag-drop reordering
- Markdown rendering in task descriptions
- Notification support
- JWT login and token-based auth
- Live Activity for active tasks
- Quick add bar for fast task creation
- Task filtering (priority, due date, completion)
- Project-based task organization with color coding
- macOS app with NavigationSplitView sidebar layout
