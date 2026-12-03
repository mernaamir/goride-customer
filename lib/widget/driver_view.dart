import 'package:cached_network_image/cached_network_image.dart';
import 'package:customer/constant/constant.dart';
import 'package:customer/model/driver_user_model.dart';
import 'package:customer/themes/app_colors.dart';
import 'package:customer/utils/fire_store_utils.dart';
import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';

class DriverView extends StatefulWidget {
  final String? driverId;

  const DriverView({super.key, this.driverId});

  @override
  State<DriverView> createState() => _DriverViewState();
}

class _DriverViewState extends State<DriverView> {
  // Fetched once per driver: a future created in build() re-read the driver
  // document on every rebuild of the order lists that host this card.
  late Future<DriverUserModel?> _driverFuture;

  @override
  void initState() {
    super.initState();
    _driverFuture = FireStoreUtils.getDriver(widget.driverId.toString());
  }

  @override
  void didUpdateWidget(covariant DriverView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.driverId != widget.driverId) {
      _driverFuture = FireStoreUtils.getDriver(widget.driverId.toString());
    }
  }

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<DriverUserModel?>(
        future: _driverFuture,
        builder: (context, snapshot) {
          switch (snapshot.connectionState) {
            case ConnectionState.waiting:
              return const SizedBox();
            case ConnectionState.done:
              if (snapshot.hasError) {
                return Text(snapshot.error.toString());
              } else {
                if (snapshot.data == null) {
                  return Column(
                    children: [
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.center,
                        children: [
                          ClipRRect(
                            borderRadius:
                                const BorderRadius.all(Radius.circular(10)),
                            child: CachedNetworkImage(
                              height: 50,
                              width: 50,
                              imageUrl: Constant.userPlaceHolder,
                              fit: BoxFit.cover,
                              placeholder: (context, url) => Constant.loader(),
                              errorWidget: (context, url, error) =>
                                  Constant.placeholderWidget(
                                      height: 50, width: 50),
                            ),
                          ),
                          const SizedBox(
                            width: 10,
                          ),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text("Asynchronous user",
                                    style: GoogleFonts.poppins(
                                        fontWeight: FontWeight.w600)),
                                Row(
                                  children: [
                                    Expanded(
                                      child: Row(
                                        children: [
                                          const Icon(
                                            Icons.star,
                                            size: 22,
                                            color: AppColors.ratingColour,
                                          ),
                                          const SizedBox(
                                            width: 5,
                                          ),
                                          Text(
                                              Constant.calculateReview(
                                                  reviewCount: "0.0",
                                                  reviewSum: "0.0"),
                                              style: GoogleFonts.poppins(
                                                  fontWeight: FontWeight.w500)),
                                        ],
                                      ),
                                    ),
                                  ],
                                )
                              ],
                            ),
                          ),
                        ],
                      ),
                    ],
                  );
                }
                DriverUserModel driverModel = snapshot.data!;
                return Column(
                  children: [
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.center,
                      children: [
                        ClipRRect(
                          borderRadius:
                              const BorderRadius.all(Radius.circular(10)),
                          child: CachedNetworkImage(
                            height: 50,
                            width: 50,
                            imageUrl:
                                Constant.safeImageUrl(driverModel.profilePic),
                            fit: BoxFit.cover,
                            placeholder: (context, url) => Constant.loader(),
                            errorWidget: (context, url, error) =>
                                Constant.placeholderWidget(
                                    height: 50, width: 50),
                          ),
                        ),
                        const SizedBox(
                          width: 10,
                        ),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(driverModel.fullName.toString(),
                                  style: GoogleFonts.poppins(
                                      fontWeight: FontWeight.w600)),
                              Row(
                                children: [
                                  Expanded(
                                    child: Row(
                                      children: [
                                        const Icon(
                                          Icons.star,
                                          size: 22,
                                          color: AppColors.ratingColour,
                                        ),
                                        const SizedBox(
                                          width: 5,
                                        ),
                                        Expanded(
                                          child: Text(
                                              Constant.calculateReview(
                                                  reviewCount: driverModel
                                                      .reviewsCount
                                                      .toString(),
                                                  reviewSum: driverModel
                                                      .reviewsSum
                                                      .toString()),
                                              style: GoogleFonts.poppins(
                                                  fontWeight: FontWeight.w500)),
                                        ),
                                      ],
                                    ),
                                  ),
                                ],
                              )
                            ],
                          ),
                        ),
                      ],
                    ),
                  ],
                );
              }
            default:
              return const Text('Error');
          }
        });
  }
}
