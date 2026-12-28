import "package:flutter/widgets.dart";

class Photobook {
  const Photobook({
    required this.title,
    required this.subtitle,
    required this.cover,
  });

  final String title;
  final String subtitle;
  final WidgetBuilder cover;
}

class PhotobookTripYear {
  const PhotobookTripYear({required this.label, required this.trips});

  final String label;
  final List<Photobook> trips;
}

class PhotobookCatalog {
  const PhotobookCatalog({
    required this.tripYears,
    required this.years,
    required this.albums,
    required this.gifts,
  });

  final List<PhotobookTripYear> tripYears;
  final List<Photobook> years;
  final List<Photobook> albums;
  final List<Photobook> gifts;
}
