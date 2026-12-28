//! Follow a DVD's own commands, from the moment it is put in, to find out
//! what it would do in a player: which titles run before its menu (warnings,
//! logos, trailers), whether a menu ever comes up, and which title its menu
//! starts as the film.
//!
//! Lengths alone can't say that for discs made in unusual ways: a reel of
//! trailers as long as an episode, several cuts of one film, titles that are
//! there to confuse copying programs, or menu tables with nothing in them.
//! The disc knows, because it has to get from one to the next by itself.
//!
//! A DVD's program chains carry small commands (8 bytes each) that set and
//! compare 16 general registers and jump between chains. They run here
//! without playing anything: each cell counts as played at once, and at a
//! menu the button the disc highlights is pressed.
//!
//! The disc is untrusted. Tables are read through bounds-checked helpers,
//! and commands, steps and navigation packs read are all capped, so a disc
//! that runs in circles just ends the walk.

use std::collections::{HashMap, HashSet, VecDeque};

use crate::discfs::{DiscFs, Entry};
use crate::structure::{be16, be32, u8at};

/// Commands run for one disc, over the whole walk.
const MAX_COMMANDS: usize = 50_000;
/// Cells passed through in one run between menus.
const MAX_CELLS: usize = 3_000;
/// Navigation packs read from one disc.
const MAX_PACKS: usize = 96;
/// Menus (with their buttons) tried while looking for the film.
const MAX_MENUS: usize = 24;
/// Cells before the menu looked at for permission to skip them.
const MAX_INTRO: usize = 24;
/// Shorter cells (black, or a still to jump from) aren't something to skip.
const INTRO_SECONDS: f64 = 2.0;

/// What the walk found.
#[derive(Clone, Debug, Default, PartialEq)]
pub struct Walk {
    /// Titles that ran before the first menu, in order.
    pub opening: Vec<u32>,
    /// The disc has a menu: a picture with buttons on it. Many discs carry
    /// menu tables with nothing in them.
    pub menu: bool,
    /// The film: what the menu starts, or what the disc starts by itself.
    pub film: Option<u32>,
    /// Whether anything before the menu can be skipped: something plays there
    /// and the disc lets a menu be called during it. None if the walk never
    /// got to a menu or film.
    pub skippable: Option<bool>,
}

/// The disc's tables, as structure.rs read them.
pub struct Tables<'a> {
    pub vmg: &'a [u8],
    pub sets: &'a HashMap<u8, Option<Vec<u8>>>,
    /// Title number by (title set, title in it).
    pub titles: HashMap<(u8, u8), u32>,
    /// Titles worked with buttons: a menu, as far as the walk goes.
    pub interactive: Vec<u32>,
    /// Titles long enough to be the film.
    pub films: Vec<u32>,
}

impl<'a> Tables<'a> {
    fn ifo(&self, s: &State) -> Option<&'a [u8]> {
        match s.domain {
            Domain::FirstPlay | Domain::Vmgm => Some(self.vmg),
            _ => self.sets.get(&s.vts)?.as_deref(),
        }
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
enum Domain {
    FirstPlay,
    /// The disc's own menus (VIDEO_TS).
    Vmgm,
    /// A title set's menus.
    Vtsm,
    Title,
}

#[derive(Clone, Debug, PartialEq, Eq, Hash)]
struct State {
    domain: Domain,
    vts: u8,
    pgcn: u16,
    /// Where the program chain is in its IFO.
    pgc: usize,
    cell: u8,
    gprm: [u16; 16],
    sprm: [u16; 24],
    /// Where a menu called from a title goes back to.
    resume: Option<(u8, u16, u8, [u16; 5])>,
}

/// A jump a command asked for.
#[derive(Clone, Copy, Debug, PartialEq)]
enum Link {
    /// Links within the chain, numbered as on the disc (LinkSubIns).
    Sub(u8),
    Pgcn(u16),
    Ptt(u16),
    Program(u8),
    Cell(u8),
    Exit,
    JumpTitle(u8),
    JumpVtsTitle(u8),
    JumpVtsPtt(u8, u16),
    FirstPlay,
    VmgmMenu(u8),
    VtsMenu { vts: u8, ttn: u8, menu: u8 },
    VmgmPgc(u16),
    /// The Call versions keep the place in the title. (resume cell, link)
    CallVmgmMenu(u8, u8),
    CallVtsMenu(u8, u8),
    CallVmgmPgc(u8, u16),
}

/// Why a run stopped.
#[derive(Clone, Debug, PartialEq)]
enum Stop {
    /// Waiting for the viewer, with these button commands (default first).
    Menu(Vec<[u8; 8]>),
    /// A title long enough to be the film started.
    Film(u32),
    /// The disc stopped, ran in circles, or its tables ran out.
    End,
}

struct Walker<'a> {
    fs: &'a dyn DiscFs,
    entries: &'a [Entry],
    t: &'a Tables<'a>,
    commands: usize,
    packs: usize,
    /// Navigation packs already read: (domain is a menu, title set, block).
    seen: HashMap<(bool, u8, u32), Option<Buttons>>,
    /// Cells played since the disc went in, while that's being noted.
    intro: Option<Vec<State>>,
}

/// The buttons a navigation pack puts up.
#[derive(Clone, Debug, PartialEq)]
struct Buttons {
    /// The one to highlight, 0 to leave it as it was.
    select: u8,
    commands: Vec<[u8; 8]>,
}

pub fn walk(fs: &dyn DiscFs, entries: &[Entry], t: &Tables) -> Walk {
    let mut w = Walker { fs, entries, t, commands: 0, packs: 0, seen: HashMap::new(), intro: Some(Vec::new()) };
    let mut out = Walk::default();
    let Some(mut s) = w.start() else { return out };
    let stop = w.run(&mut s, Link::FirstPlay, &mut out.opening);
    let intro = w.intro.take().unwrap_or_default();
    if stop != Stop::End {
        // The menu's own animation leads into it: that isn't skipped.
        let own = |c: &State| s.domain != Domain::Title && (c.domain, c.vts, c.pgcn) == (s.domain, s.vts, s.pgcn);
        out.skippable = Some(intro.iter().filter(|c| !own(c)).take(MAX_INTRO).any(|c| w.may_leave(c)));
    }
    match stop {
        Stop::Film(n) => {
            out.film = Some(n);
            out.menu = w.any_menu();
        }
        Stop::End => out.menu = w.any_menu(),
        Stop::Menu(buttons) => {
            out.menu = !buttons.is_empty() || w.any_menu();
            // One film: nothing to ask the menus.
            out.film = match t.films[..] {
                [] => None,
                [only] => Some(only),
                _ => w.press(s, buttons),
            };
        }
    }
    // The film isn't part of what comes before it.
    out.opening.retain(|n| Some(*n) != out.film);
    out
}

impl Walker<'_> {
    fn start(&self) -> Option<State> {
        let mut sprm = [0u16; 24];
        sprm[0] = u16::from_be_bytes(*b"en");
        sprm[1] = 15; // no audio chosen
        sprm[2] = 62; // no subtitles chosen
        (sprm[3], sprm[4], sprm[5], sprm[7]) = (1, 1, 1, 1);
        sprm[8] = 1 << 10; // the first button
        sprm[12] = u16::from_be_bytes(*b"US");
        sprm[13] = 15; // no parental limit
        sprm[14] = 0x0C00; // a 16:9 screen
        sprm[15] = 0x7CFC; // every audio format
        sprm[16] = u16::from_be_bytes(*b"en");
        sprm[18] = u16::from_be_bytes(*b"en");
        // A player from the first region the disc allows: the others lead to
        // a "wrong region" notice.
        let refused = u8at(self.t.vmg, 0x23)?;
        sprm[20] = 1 << (0..8).find(|r| refused & (1 << r) == 0).unwrap_or(0);
        Some(State { domain: Domain::FirstPlay, vts: 1, pgcn: 0, pgc: 0, cell: 0, gprm: [0; 16], sprm, resume: None })
    }

    /// Whether any menu chain has buttons, or the disc keeps a menu in a
    /// title. Assumed so when there are too many to look through.
    fn any_menu(&mut self) -> bool {
        if !self.t.interactive.is_empty() {
            return true;
        }
        let Some(mut s) = self.start() else { return false };
        let mut sets: Vec<u8> = self.t.sets.keys().copied().collect();
        sets.sort_unstable();
        for vts in std::iter::once(0).chain(sets) {
            (s.domain, s.vts) = (if vts == 0 { Domain::Vmgm } else { Domain::Vtsm }, vts);
            let chains = self.unit(&s).and_then(|(b, at)| be16(b, at)).unwrap_or(0);
            for pgcn in 1..=chains.min(200) {
                let Some(pgc) = self.find(&s, pgcn) else { continue };
                s.pgc = pgc;
                let cells = self.ifo(&s).and_then(|b| u8at(b, pgc + 3)).unwrap_or(0);
                for cell in 1..=cells {
                    s.cell = cell;
                    if self.packs >= MAX_PACKS || self.cell_buttons(&s).is_some() {
                        return true;
                    }
                }
            }
        }
        false
    }

    /// Try the buttons of a menu, and of the menus they lead to, nearest
    /// first and the highlighted one before the rest, until one starts a film.
    fn press(&mut self, s: State, buttons: Vec<[u8; 8]>) -> Option<u32> {
        let mut todo = VecDeque::from([(s, buttons)]);
        let mut tried = HashSet::new();
        let mut menus = 0;
        while let Some((s, buttons)) = todo.pop_front() {
            if !tried.insert((s.domain, s.vts, s.pgcn, s.cell)) {
                continue;
            }
            menus += 1;
            if menus > MAX_MENUS {
                return None;
            }
            for cmd in buttons {
                let mut next = s.clone();
                let Some(Some(link)) = self.command(&cmd, &mut next).map(|(l, _)| l) else { continue };
                match self.run(&mut next, link, &mut Vec::new()) {
                    Stop::Film(n) => return Some(n),
                    Stop::Menu(b) => todo.push_back((next, b)),
                    Stop::End => {}
                }
            }
        }
        None
    }

    fn ifo(&self, s: &State) -> Option<&[u8]> {
        self.t.ifo(s)
    }

    /// Whether the disc lets a menu be called during this cell. The chain
    /// and each navigation pack can forbid it; the cell's first and last
    /// packs stand for the rest.
    fn may_leave(&self, s: &State) -> bool {
        const TITLE_AND_ROOT_MENU: u32 = 1 << 10 | 1 << 11;
        let (Some(b), Some(cell)) = (self.ifo(s), self.cell_at(s)) else { return false };
        let chain = be32(b, s.pgc + 8).unwrap_or(0);
        let vts = if s.domain == Domain::Vmgm { 0 } else { s.vts };
        [8, 16].into_iter().any(|o| {
            let pack = be32(b, cell + o).and_then(|n| self.pack(s.domain != Domain::Title, vts, n));
            let here = pack.filter(|p| crate::structure::nav_buttons(p).is_some()).and_then(|p| be32(&p, 0x35)).unwrap_or(0);
            (chain | here) & TITLE_AND_ROOT_MENU != TITLE_AND_ROOT_MENU
        })
    }

    /// Run from a jump until the disc waits for someone, starts a film, or
    /// stops. Titles passed on the way are added to `played`.
    fn run(&mut self, s: &mut State, first: Link, played: &mut Vec<u32>) -> Stop {
        let mut link = first;
        let mut seen = HashSet::new();
        for _ in 0..MAX_CELLS {
            // Follow jumps until there is a cell to play.
            let mut hops = 0;
            loop {
                hops += 1;
                if hops > 500 || self.commands > MAX_COMMANDS {
                    return Stop::End;
                }
                match self.follow(s, link) {
                    Some(Some(next)) => link = next,
                    Some(None) => break,
                    None => return Stop::End,
                }
            }
            if !seen.insert(s.clone()) {
                return Stop::End; // back where it was with nothing changed
            }
            if s.domain == Domain::Title {
                let n = self.t.titles.get(&(s.vts, s.sprm[5] as u8)).copied().unwrap_or(0);
                if self.t.interactive.contains(&n) {
                    return Stop::Menu(self.cell_buttons(s).unwrap_or_default());
                }
                if self.t.films.contains(&n) {
                    return Stop::Film(n);
                }
                if n != 0 && !played.contains(&n) {
                    played.push(n);
                }
            } else if let Some(b) = self.cell_buttons(s) {
                return Stop::Menu(b);
            }
            let (Some(b), Some(cell)) = (self.t.ifo(s), self.cell_at(s)) else { return Stop::End };
            let cell_seconds = crate::structure::pgc_seconds(b, cell).unwrap_or(0.0);
            if let Some(v) = self.intro.as_mut().filter(|_| cell_seconds >= INTRO_SECONDS) {
                v.push(s.clone());
            }
            let still = u8at(b, cell + 2).unwrap_or(0);
            let chain_still = u8at(b, s.pgc + 0xA2).unwrap_or(0);
            let last = s.cell >= u8at(b, s.pgc + 3).unwrap_or(0);
            if still == 255 || (last && chain_still == 255) {
                return Stop::Menu(Vec::new()); // it waits, with nothing to press
            }
            link = match self.after_cell(s, cell) {
                Some(l) => l,
                None => return Stop::End,
            };
        }
        Stop::End
    }

    /// Offset of the current cell's playback entry.
    fn cell_at(&self, s: &State) -> Option<usize> {
        let b = self.ifo(s)?;
        let table = be16(b, s.pgc + 0xE8)? as usize;
        (table != 0 && s.cell >= 1 && s.cell <= u8at(b, s.pgc + 3)?).then(|| s.pgc + table + (s.cell as usize - 1) * 24)
    }

    /// The cell has played: its command, then the next cell.
    fn after_cell(&mut self, s: &mut State, cell: usize) -> Option<Link> {
        let b = self.ifo(s)?;
        let nr = u8at(b, cell + 3)? as usize;
        if nr != 0 {
            let cmd = commands(b, s.pgc, Part::Cell).get(nr - 1).copied();
            if let Some(c) = cmd {
                if let (Some(l), _) = self.command(&c, s)? {
                    return Some(l);
                }
            }
        }
        let b = self.ifo(s)?;
        let cells = u8at(b, s.pgc + 3)?;
        // The other angles of an angle block don't play.
        let table = s.pgc + be16(b, s.pgc + 0xE8)? as usize;
        let mode = |c: u8| u8at(b, table + (c as usize - 1) * 24).unwrap_or(0) >> 6;
        let mut next = s.cell.checked_add(1)?;
        if mode(s.cell) != 0 {
            while next <= cells && mode(next) >= 2 {
                next = next.checked_add(1)?;
            }
        }
        Some(if next > cells { Link::Sub(0x0D) } else { Link::Cell(next) })
    }

    /// Carry out one jump. Some(None): a cell is ready to play. None: the
    /// disc stops here.
    fn follow(&mut self, s: &mut State, link: Link) -> Option<Option<Link>> {
        let b = self.ifo(s)?;
        let programs = |b: &[u8], pgc: usize| u8at(b, pgc + 2).unwrap_or(0);
        match link {
            Link::Exit => None,
            Link::FirstPlay => {
                let at = be32(self.t.vmg, 0x84)? as usize;
                s.domain = Domain::FirstPlay;
                if at == 0 {
                    // No first-play chain: the disc's first menu chain.
                    s.domain = Domain::Vmgm;
                    return self.enter(s, 1, None);
                }
                (s.pgc, s.pgcn) = (at, 0);
                self.chain(s, None)
            }
            Link::Sub(op) => match op {
                0x01 => { let c = s.cell; Some(self.cell(s, c)) }
                0x02 => { let c = s.cell.checked_add(1)?; Some(self.cell(s, c)) }
                0x03 => { let c = s.cell.checked_sub(1)?; Some(self.cell(s, c)) }
                0x05 => { let p = self.program_of(s)?; Some(self.program(s, p)) }
                0x06 => {
                    let p = self.program_of(s)? + 1;
                    if p > programs(b, s.pgc) { Some(Some(Link::Sub(0x0D))) } else { Some(self.program(s, p)) }
                }
                0x07 => { let p = self.program_of(s)?.checked_sub(1)?; Some(self.program(s, p)) }
                0x09 => self.chain(s, None),
                0x0A => { let n = be16(b, s.pgc + 0x9C)?; self.enter(s, n, None) }
                0x0B => { let n = be16(b, s.pgc + 0x9E)?; self.enter(s, n, None) }
                0x0C => { let n = be16(b, s.pgc + 0xA0)?; self.enter(s, n, None) }
                0x0D => {
                    let cmds = commands(b, s.pgc, Part::Post);
                    if let Some(l) = self.program_run(&cmds, s)? {
                        return Some(Some(l));
                    }
                    let n = be16(self.ifo(s)?, s.pgc + 0x9C)?;
                    self.enter(s, n, None)
                }
                0x10 => {
                    let (vts, pgcn, cell, regs) = s.resume?;
                    (s.domain, s.vts) = (Domain::Title, vts);
                    (s.pgc, s.pgcn) = (self.find(s, pgcn)?, pgcn);
                    s.sprm[4..9].copy_from_slice(&regs);
                    Some(self.cell(s, cell.max(1)))
                }
                _ => None,
            },
            Link::Pgcn(n) => self.enter(s, n, None),
            Link::Program(p) => Some(self.program(s, p)),
            Link::Cell(c) => Some(self.cell(s, c)),
            Link::Ptt(p) => {
                let (pgcn, prog) = self.part(s.vts, s.sprm[5] as u8, p)?;
                (s.pgc, s.pgcn) = (self.find(s, pgcn)?, pgcn);
                Some(self.program(s, prog))
            }
            Link::JumpTitle(n) => {
                let e = be32(self.t.vmg, 0xC4)? as usize * 2048 + 8 + (n as usize).checked_sub(1)? * 12;
                let (vts, ttn) = (u8at(self.t.vmg, e + 6)?, u8at(self.t.vmg, e + 7)?);
                s.vts = vts;
                self.title(s, ttn, 1, true)
            }
            Link::JumpVtsTitle(ttn) => self.title(s, ttn, 1, true),
            Link::JumpVtsPtt(ttn, part) => self.title(s, ttn, part.max(1), false),
            Link::VmgmMenu(id) => { s.domain = Domain::Vmgm; self.menu(s, id) }
            Link::VtsMenu { vts, ttn, menu } => {
                if vts != 0 {
                    s.vts = vts;
                }
                s.domain = Domain::Vtsm;
                s.sprm[5] = ttn as u16;
                self.menu(s, menu)
            }
            Link::VmgmPgc(n) => { s.domain = Domain::Vmgm; self.enter(s, n, None) }
            Link::CallVmgmMenu(cell, id) => { self.keep_place(s, cell); s.domain = Domain::Vmgm; self.menu(s, id) }
            Link::CallVtsMenu(cell, id) => { self.keep_place(s, cell); s.domain = Domain::Vtsm; self.menu(s, id) }
            Link::CallVmgmPgc(cell, n) => { self.keep_place(s, cell); s.domain = Domain::Vmgm; self.enter(s, n, None) }
        }
    }

    fn keep_place(&self, s: &mut State, cell: u8) {
        if s.domain == Domain::Title {
            let regs = s.sprm[4..9].try_into().unwrap();
            s.resume = Some((s.vts, s.pgcn, if cell != 0 { cell } else { s.cell }, regs));
        }
    }

    /// Start title `ttn` of the current title set at a chapter.
    fn title(&mut self, s: &mut State, ttn: u8, part: u16, from_top: bool) -> Option<Option<Link>> {
        let (pgcn, prog) = self.part(s.vts, ttn, part)?;
        s.domain = Domain::Title;
        s.sprm[4] = self.t.titles.get(&(s.vts, ttn)).copied().unwrap_or(0) as u16;
        (s.sprm[5], s.sprm[7]) = (ttn as u16, part);
        self.enter(s, pgcn, (!from_top).then_some(prog))
    }

    /// The program chain and program of a chapter (the part-of-title table).
    fn part(&self, vts: u8, ttn: u8, part: u16) -> Option<(u16, u8)> {
        let b = self.t.sets.get(&vts)?.as_deref()?;
        let t = be32(b, 0xC8)? as usize * 2048;
        if t == 0 || ttn == 0 || ttn as u16 > be16(b, t)? {
            return None;
        }
        let at = be32(b, t + 8 + (ttn as usize - 1) * 4)? as usize + (part as usize).checked_sub(1)? * 4;
        Some((be16(b, t + at)?, be16(b, t + at + 2)? as u8))
    }

    fn menu(&mut self, s: &mut State, id: u8) -> Option<Option<Link>> {
        let (b, unit) = self.unit(s)?;
        let n = be16(b, unit)?;
        let hit = (0..n.min(999)).find(|&i| u8at(b, unit + 8 + i as usize * 8) == Some(0x80 | id))?;
        self.enter(s, hit + 1, None)
    }

    /// The chain table of the current domain: a menu's in English, or the
    /// first language there is.
    fn unit(&self, s: &State) -> Option<(&[u8], usize)> {
        let b = self.ifo(s)?;
        let at = match s.domain {
            Domain::Title => return Some((b, be32(b, 0xCC).filter(|&v| v != 0)? as usize * 2048)),
            Domain::Vtsm => 0xD0,
            _ => 0xC8,
        };
        let base = be32(b, at).filter(|&v| v != 0)? as usize * 2048;
        let n = be16(b, base)?.min(100) as usize;
        let i = (0..n).find(|&i| be16(b, base + 8 + i * 8) == Some(s.sprm[0])).unwrap_or(0);
        Some((b, base + be32(b, base + 8 + i * 8 + 4)? as usize))
    }

    fn find(&self, s: &State, pgcn: u16) -> Option<usize> {
        let (b, unit) = self.unit(s)?;
        if pgcn == 0 || pgcn > be16(b, unit)? {
            return None;
        }
        let pgc = unit + be32(b, unit + 8 + (pgcn as usize - 1) * 8 + 4)? as usize;
        (pgc + 0xEC <= b.len()).then_some(pgc)
    }

    fn enter(&mut self, s: &mut State, pgcn: u16, prog: Option<u8>) -> Option<Option<Link>> {
        let pgc = self.find(s, pgcn)?;
        (s.pgc, s.pgcn) = (pgc, pgcn);
        if s.domain == Domain::Title {
            s.sprm[6] = pgcn;
        }
        self.chain(s, prog)
    }

    /// Start the chain: its pre-commands, then its first program.
    fn chain(&mut self, s: &mut State, prog: Option<u8>) -> Option<Option<Link>> {
        s.cell = 1;
        let cmds = commands(self.ifo(s)?, s.pgc, Part::Pre);
        if let Some(l) = self.program_run(&cmds, s)? {
            return Some(Some(l));
        }
        Some(self.program(s, prog.unwrap_or(1)))
    }

    fn program(&self, s: &mut State, prog: u8) -> Option<Link> {
        let cell = (|| {
            let b = self.ifo(s)?;
            let map = be16(b, s.pgc + 0xE6)? as usize;
            if map == 0 || prog == 0 || prog > u8at(b, s.pgc + 2)? {
                return None;
            }
            u8at(b, s.pgc + map + prog as usize - 1)
        })();
        match cell {
            Some(c) => self.cell(s, c),
            None => Some(Link::Sub(0x0D)), // nothing to play: on to the post-commands
        }
    }

    /// Ready to play a cell (None), or the chain's end if there's no such one.
    fn cell(&self, s: &mut State, c: u8) -> Option<Link> {
        s.cell = c;
        if self.cell_at(s).is_none() { Some(Link::Sub(0x0D)) } else { None }
    }

    fn program_of(&self, s: &State) -> Option<u8> {
        let b = self.ifo(s)?;
        let map = s.pgc + be16(b, s.pgc + 0xE6)? as usize;
        (1..=u8at(b, s.pgc + 2)?).rev().find(|&p| u8at(b, map + p as usize - 1).is_some_and(|c| c <= s.cell))
    }

    /// The buttons over the current cell, the highlighted one first. They're
    /// in the navigation pack that opens each video unit; a cell often gets
    /// them only at its end, so its last one is read before its first.
    fn cell_buttons(&mut self, s: &State) -> Option<Vec<[u8; 8]>> {
        let cell = self.cell_at(s)?;
        let b = self.ifo(s)?;
        let (first, last) = (be32(b, cell + 8)?, be32(b, cell + 16)?);
        let menu = s.domain != Domain::Title;
        let vts = if s.domain == Domain::Vmgm { 0 } else { s.vts };
        for block in [last, first] {
            let key = (menu, vts, block);
            if !self.seen.contains_key(&key) {
                if self.packs >= MAX_PACKS {
                    return None;
                }
                self.packs += 1;
                let found = self.pack(menu, vts, block).and_then(|b| buttons(&b));
                self.seen.insert(key, found);
            }
            if let Some(Some(b)) = self.seen.get(&key) {
                let mut v = b.commands.clone();
                let on = if b.select != 0 { b.select as usize } else { (s.sprm[8] >> 10) as usize };
                if on >= 1 && on <= v.len() {
                    v[..on].rotate_right(1);
                }
                return Some(v);
            }
        }
        None
    }

    fn pack(&self, menu: bool, vts: u8, block: u32) -> Option<[u8; 2048]> {
        let read = |name: &str, n: u64| self.fs.blocks(&["VIDEO_TS", name], &[n]).ok()?.pop()?;
        if menu {
            return match vts {
                0 => read("VIDEO_TS.VOB", block as u64),
                _ => read(&format!("VTS_{vts:02}_0.VOB"), block as u64),
            };
        }
        // A title's video is split over up to nine files, counted as one.
        let mut n = block as u64;
        for part in 1..=9 {
            let name = format!("VTS_{vts:02}_{part}.VOB");
            let e = self.entries.iter().find(|e| !e.is_dir && e.name.eq_ignore_ascii_case(&name))?;
            if n < e.size / 2048 {
                return read(&name, n);
            }
            n -= e.size / 2048;
        }
        None
    }

    // ---- commands -------------------------------------------------------------

    /// Run a list of commands. The jump that ended it, if one did.
    fn program_run(&mut self, cmds: &[[u8; 8]], s: &mut State) -> Option<Option<Link>> {
        let mut i = 0;
        while let Some(c) = cmds.get(i) {
            match self.command(c, s)? {
                (Some(l), _) => return Some(Some(l)),
                (None, 0) => i += 1,
                (None, line) => i = line - 1,
            }
        }
        Some(None)
    }

    /// Run one command: the jump it makes, and the line to go to (1-based, 0
    /// for the next one). None once the disc has used up its commands.
    fn command(&mut self, c: &[u8; 8], s: &mut State) -> Option<(Option<Link>, usize)> {
        self.commands += 1;
        if self.commands > MAX_COMMANDS {
            return None;
        }
        let imm_set = c[0] & 0x10 != 0;
        let op = c[0] & 0x0F;
        let cmp = (c[1] >> 4) & 7;
        let imm_cmp = c[1] & 0x80 != 0;
        let word = |o: usize| u16::from_be_bytes([c[o], c[o + 1]]);
        // A register by its number: 0x80 and up are the player's own.
        let reg = |s: &State, r: u8| if r & 0x80 != 0 { s.sprm.get((r & 0x1F) as usize).copied().unwrap_or(0) }
                                     else { s.gprm[(r & 15) as usize] };
        let value = |s: &State, imm: bool, o: usize| if imm { word(o) } else { reg(s, c[o + 1]) };
        let holds = |a: u16, b: u16| match cmp {
            0 => true, 1 => a & b != 0, 2 => a == b, 3 => a != b, 4 => a >= b, 5 => a > b, 6 => a <= b, _ => a < b,
        };
        let sub = || { let n = c[7] & 0x1F; (n != 0 && n <= 0x10).then_some(Link::Sub(n)) };
        let button = |s: &mut State, o: usize| if c[o] >> 2 != 0 { s.sprm[8] = ((c[o] >> 2) as u16) << 10 };
        let linked = |s: &mut State| -> Option<Link> {
            match c[1] & 0x0F {
                1 => { button(s, 6); sub() }
                4 => Some(Link::Pgcn(word(6) & 0x7FFF)),
                5 => { button(s, 6); Some(Link::Ptt(word(6) & 0x3FF)) }
                6 => { button(s, 6); Some(Link::Program(c[7] & 0x7F)) }
                7 => { button(s, 6); Some(Link::Cell(c[7])) }
                _ => None,
            }
        };
        let jump = match c[0] >> 5 {
            0 => {
                if !holds(reg(s, c[3]), value(s, imm_cmp, 4)) {
                    return Some((None, 0));
                }
                return Some((None, match c[1] & 0x0F {
                    1 => c[7] as usize,
                    2 => usize::MAX, // break: past the last line
                    3 => { s.sprm[13] = (c[6] & 15) as u16; c[7] as usize }
                    _ => 0,
                }));
            }
            1 if imm_set => {
                if !holds(reg(s, c[6]), reg(s, c[7])) {
                    return Some((None, 0));
                }
                let (ttn, menu) = (c[5] & 0x7F, c[5] & 0x0F);
                match (c[1] & 0x0F, c[5] >> 6) {
                    (1, _) => Some(Link::Exit),
                    (2, _) => Some(Link::JumpTitle(ttn)),
                    (3, _) => Some(Link::JumpVtsTitle(ttn)),
                    (5, _) => Some(Link::JumpVtsPtt(ttn, word(2) & 0x3FF)),
                    (6, 0) | (8, 0) => Some(Link::FirstPlay),
                    (6, 1) => Some(Link::VmgmMenu(menu)),
                    (6, 2) => Some(Link::VtsMenu { vts: c[4], ttn: c[3], menu }),
                    (6, _) => Some(Link::VmgmPgc(word(2) & 0x7FFF)),
                    (8, 1) => Some(Link::CallVmgmMenu(c[4], menu)),
                    (8, 2) => Some(Link::CallVtsMenu(c[4], menu)),
                    (8, _) => Some(Link::CallVmgmPgc(c[4], word(2) & 0x7FFF)),
                    _ => None,
                }
            }
            1 => if holds(reg(s, c[3]), value(s, imm_cmp, 4)) { linked(s) } else { None },
            2 => {
                if !holds(reg(s, c[6]), reg(s, c[7])) {
                    return Some((None, 0));
                }
                match op {
                    1 => for i in 1..=3usize {
                        let v = c[2 + i];
                        if v & 0x80 != 0 {
                            s.sprm[i] = if imm_set { (v & 0x7F) as u16 } else { s.gprm[(v & 15) as usize] };
                        }
                    },
                    2 => (s.sprm[9], s.sprm[10]) = (value(s, imm_set, 2), c[5] as u16),
                    // A register that counts seconds stands still here.
                    3 => s.gprm[(c[5] & 15) as usize] = value(s, imm_set, 2),
                    6 => s.sprm[8] = value(s, imm_set, 4),
                    _ => {}
                }
                linked(s)
            }
            3 => {
                if !holds(reg(s, c[2]), value(s, imm_cmp, 6)) {
                    return Some((None, 0));
                }
                let v = value(s, imm_set, 4);
                set(s, op, c[3] & 15, c[5] & 15, v);
                // With a link the comparison's bytes hold the link instead.
                linked(s)
            }
            k @ 4..=6 => {
                let test = |s: &State| holds(s.gprm[(c[1] & 15) as usize], value(s, imm_cmp, 4));
                let assign = |s: &mut State| { let v = value(s, imm_set, 2); set(s, op, c[1] & 15, c[3] & 15, v) };
                let go = match k {
                    4 => { assign(s); test(s) }
                    5 => { let y = test(s); if y { assign(s) } y }
                    _ => { if test(s) { assign(s) } true }
                };
                if go { button(s, 6); sub() } else { None }
            }
            _ => None,
        };
        Some((jump, 0))
    }
}

/// The arithmetic of the set commands.
fn set(s: &mut State, op: u8, r: u8, r2: u8, v: u16) {
    let old = s.gprm[r as usize];
    s.gprm[r as usize] = match op {
        1 => v,
        2 => { s.gprm[r2 as usize] = old; v }
        3 => old.saturating_add(v),
        4 => old.saturating_sub(v),
        5 => old.saturating_mul(v),
        6 => old.checked_div(v).unwrap_or(0xFFFF),
        7 => old.checked_rem(v).unwrap_or(0xFFFF),
        8 => 1, // "random" from 1 to v
        9 => old & v,
        10 => old | v,
        11 => old ^ v,
        _ => old,
    };
}

#[derive(Clone, Copy, PartialEq)]
enum Part { Pre, Post, Cell }

/// One of a chain's three command lists.
fn commands(b: &[u8], pgc: usize, part: Part) -> Vec<[u8; 8]> {
    let read = || {
        let at = pgc + be16(b, pgc + 0xE4).filter(|&o| o != 0)? as usize;
        let n = [be16(b, at)?, be16(b, at + 2)?, be16(b, at + 4)?].map(|n| n.min(255) as usize);
        let (skip, count) = match part { Part::Pre => (0, n[0]), Part::Post => (n[0], n[1]), Part::Cell => (n[0] + n[1], n[2]) };
        let from = at + 8 + skip * 8;
        Some((0..count).map_while(|i| b.get(from + i * 8..from + i * 8 + 8)?.try_into().ok()).collect())
    };
    read().unwrap_or_default()
}

/// The buttons in a navigation pack, or None if it has none up.
fn buttons(b: &[u8; 2048]) -> Option<Buttons> {
    if crate::structure::nav_buttons(b)? == 0 {
        return None;
    }
    let hli = crate::structure::HIGHLIGHT;
    let n = (b[hli + 17] & 0x3F).min(36) as usize;
    let commands = (0..n).map(|i| {
        let at = hli + 0x2E + i * 18 + 10;
        b[at..at + 8].try_into().unwrap()
    }).collect();
    Some(Buttons { select: b[hli + 20] & 0x3F, commands })
}

/// A small disc in memory, for the tests here and in structure.rs.
#[cfg(test)]
pub(crate) mod fake {
    use super::*;

    pub struct Disc {
        pub files: Vec<(String, Vec<u8>)>,
    }

    impl DiscFs for Disc {
        fn list(&self, path: &[&str]) -> std::io::Result<Option<Vec<Entry>>> {
            Ok((path == ["VIDEO_TS"]).then(|| self.files.iter()
                .map(|(n, d)| Entry { name: n.clone(), is_dir: false, size: d.len() as u64 }).collect()))
        }
        fn read(&self, path: &[&str], _: u64) -> std::io::Result<Option<Vec<u8>>> {
            Ok(self.files.iter().find(|f| path.len() == 2 && f.0 == path[1]).map(|f| f.1.clone()))
        }
        fn blocks(&self, path: &[&str], which: &[u64]) -> std::io::Result<Vec<Option<[u8; 2048]>>> {
            let f = self.files.iter().find(|f| f.0 == path[1]);
            Ok(which.iter().map(|&n| f?.1.get(n as usize * 2048..(n as usize + 1) * 2048)?.try_into().ok()).collect())
        }
    }

    fn put16(b: &mut [u8], o: usize, v: u16) { b[o..o + 2].copy_from_slice(&v.to_be_bytes()) }
    fn put32(b: &mut [u8], o: usize, v: u32) { b[o..o + 4].copy_from_slice(&v.to_be_bytes()) }

    /// A chain of one cell (none if `cells` is false) that runs `minutes`.
    pub fn chain(minutes: u8, cells: bool, sector: u32, pre: &[[u8; 8]], post: &[[u8; 8]]) -> Vec<u8> {
        let mut p = vec![0u8; 0xEC];
        if cells {
            (p[2], p[3]) = (1, 1);
        }
        p[4] = (minutes / 60 / 10) << 4 | minutes / 60 % 10;
        p[5] = (minutes % 60 / 10) << 4 | minutes % 60 % 10;
        p[7] = 0xC0;
        put16(&mut p, 0x0C, 0x8000); // audio stream 0
        put16(&mut p, 0xE4, 0xEC);
        let mut cmd = vec![0u8; 8];
        put16(&mut cmd, 0, pre.len() as u16);
        put16(&mut cmd, 2, post.len() as u16);
        for c in pre.iter().chain(post) {
            cmd.extend_from_slice(c);
        }
        p.extend(cmd);
        if cells {
            let map = p.len() as u16;
            put16(&mut p, 0xE6, map);
            put16(&mut p, 0xE8, map + 2);
            p.extend([1, 0]);
            let mut cell = vec![0u8; 24];
            put32(&mut cell, 8, sector);
            put32(&mut cell, 16, sector);
            p.extend(cell);
        }
        p
    }

    /// A chain table: count, then (entry id, offset) and the chains.
    fn table(chains: &[(u8, Vec<u8>)]) -> Vec<u8> {
        let mut t = vec![0u8; 8 + chains.len() * 8];
        put16(&mut t, 0, chains.len() as u16);
        for (i, (id, c)) in chains.iter().enumerate() {
            t[8 + i * 8] = *id;
            let at = t.len() as u32;
            put32(&mut t, 8 + i * 8 + 4, at);
            t.extend_from_slice(c);
        }
        t
    }

    /// A menu picture whose buttons run `cmds`.
    pub fn menu_pack(cmds: &[[u8; 8]]) -> Vec<u8> {
        let mut b = vec![0u8; 2048];
        b[0x26..0x2A].copy_from_slice(&[0, 0, 1, 0xBF]);
        let h = crate::structure::HIGHLIGHT;
        b[h + 1] = 1;
        b[h + 17] = cmds.len() as u8;
        for (i, c) in cmds.iter().enumerate() {
            let at = h + 0x2E + i * 18 + 10;
            b[at..at + 8].copy_from_slice(c);
        }
        b
    }

    /// A disc with its titles in one title set (title n is chain n there).
    pub fn disc(first_play: Vec<u8>, menus: &[(u8, Vec<u8>)], menu_vob: Vec<u8>, titles: &[Vec<u8>]) -> Disc {
        let mut vmg = vec![0u8; 2048];
        vmg[..12].copy_from_slice(b"DVDVIDEO-VMG");
        put16(&mut vmg, 0x3E, 1);
        put32(&mut vmg, 0x84, 0x400);
        put32(&mut vmg, 0xC4, 1);
        vmg[0x400..0x400 + first_play.len()].copy_from_slice(&first_play);
        let mut tt = vec![0u8; 8 + titles.len() * 12];
        put16(&mut tt, 0, titles.len() as u16);
        for i in 0..titles.len() {
            let e = 8 + i * 12;
            (tt[e + 1], tt[e + 3], tt[e + 6], tt[e + 7]) = (1, 1, 1, i as u8 + 1);
        }
        tt.resize(tt.len().next_multiple_of(2048), 0);
        vmg.extend(tt);
        if !menus.is_empty() {
            let at = (vmg.len() / 2048) as u32;
            put32(&mut vmg, 0xC8, at);
            let mut ut = vec![0u8; 16];
            put16(&mut ut, 0, 1);
            ut[8..10].copy_from_slice(b"ja");
            put32(&mut ut, 12, 16);
            ut.extend(table(menus));
            ut.resize(ut.len().next_multiple_of(2048), 0);
            vmg.extend(ut);
        }
        let last = (vmg.len() / 2048 - 1) as u32;
        put32(&mut vmg, 0x1C, last);

        let mut vts = vec![0u8; 2048];
        vts[..12].copy_from_slice(b"DVDVIDEO-VTS");
        put16(&mut vts, 0x202, 1); // one audio stream
        put32(&mut vts, 0xC8, 1);
        let mut ptt = vec![0u8; 8 + titles.len() * 8];
        put16(&mut ptt, 0, titles.len() as u16);
        for i in 0..titles.len() {
            let at = 8 + titles.len() * 4 + i * 4;
            put32(&mut ptt, 8 + i * 4, at as u32);
            put16(&mut ptt, at, i as u16 + 1);
            put16(&mut ptt, at + 2, 1);
        }
        let end = ptt.len() as u32 - 1;
        put32(&mut ptt, 4, end);
        ptt.resize(ptt.len().next_multiple_of(2048), 0);
        vts.extend(ptt);
        let at = (vts.len() / 2048) as u32;
        put32(&mut vts, 0xCC, at);
        vts.extend(table(&titles.iter().map(|t| (0x81, t.clone())).collect::<Vec<_>>()));
        vts.resize(vts.len().next_multiple_of(2048), 0);
        let last = (vts.len() / 2048 - 1) as u32;
        put32(&mut vts, 0x1C, last);
        Disc { files: vec![("VIDEO_TS.IFO".into(), vmg), ("VIDEO_TS.VOB".into(), menu_vob),
                           ("VTS_01_0.IFO".into(), vts), ("VTS_01_1.VOB".into(), vec![0; 4096])] }
    }

    pub fn jump_title(n: u8) -> [u8; 8] { [0x30, 2, 0, 0, 0, n, 0, 0] }
    pub fn jump_title_menu() -> [u8; 8] { [0x30, 6, 0, 0, 0, 0x42, 0, 0] }
    pub fn call_title_menu() -> [u8; 8] { [0x30, 8, 0, 0, 1, 0x42, 0, 0] }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn walker_run(cmds: &[[u8; 8]]) -> (Option<Link>, State) {
        let vmg = vec![0u8; 2048];
        let sets = HashMap::new();
        let t = Tables { vmg: &vmg, sets: &sets, titles: HashMap::new(), interactive: vec![], films: vec![] };
        let fs = fake::Disc { files: vec![] };
        let mut w = Walker { fs: &fs, entries: &[], t: &t, commands: 0, packs: 0, seen: HashMap::new(), intro: Some(Vec::new()) };
        let mut s = w.start().unwrap();
        let l = w.program_run(cmds, &mut s).unwrap_or(None);
        (l, s)
    }

    #[test]
    fn arithmetic_and_comparison() {
        // g1 = 5; g1 += 3; if g1 == 8 goto 5; exit; jump to title 7
        let (l, s) = walker_run(&[
            [0x71, 0, 0, 1, 0, 5, 0, 0],
            [0x73, 0, 0, 1, 0, 3, 0, 0],
            [0x00, 0xA1, 0, 1, 0, 8, 0, 5],
            [0x30, 1, 0, 0, 0, 0, 0, 0],
            fake::jump_title(7),
        ]);
        assert_eq!(l, Some(Link::JumpTitle(7)));
        assert_eq!(s.gprm[1], 8);
        // Division by zero, underflow and swap don't panic.
        let (_, s) = walker_run(&[
            [0x71, 0, 0, 2, 0, 9, 0, 0],
            [0x76, 0, 0, 2, 0, 0, 0, 0],
            [0x74, 0, 0, 3, 0, 9, 0, 0],
            [0x62, 0, 0, 2, 0, 3, 0, 0],
        ]);
        assert_eq!((s.gprm[2], s.gprm[3]), (0, 0xFFFF));
    }

    #[test]
    fn endless_command_loops_end() {
        assert_eq!(walker_run(&[[0, 1, 0, 0, 0, 0, 0, 1]]).0, None);
    }

    #[test]
    fn menu_calls_and_audio_choice() {
        assert_eq!(walker_run(&[[0x30, 6, 0, 1, 2, 0x83, 0, 0]]).0, Some(Link::VtsMenu { vts: 2, ttn: 1, menu: 3 }));
        assert_eq!(walker_run(&[fake::call_title_menu()]).0, Some(Link::CallVmgmMenu(1, 2)));
        // Audio stream 1, subtitle stream 0x41, by number.
        let (_, s) = walker_run(&[[0x51, 0, 0, 0x81, 0xC1, 0, 0, 0]]);
        assert_eq!((s.sprm[1], s.sprm[2], s.sprm[3]), (1, 0x41, 1));
    }
}
