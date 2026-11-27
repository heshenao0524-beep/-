class HelpSection {
  const HelpSection(this.title, this.items);

  final String title;
  final List<HelpItem> items;
}

class HelpItem {
  const HelpItem(this.title, this.content);

  final String title;
  final String content;
}
